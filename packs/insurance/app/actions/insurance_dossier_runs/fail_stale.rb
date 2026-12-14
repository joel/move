# frozen_string_literal: true

# pack_public: true -- public API of packs/insurance: FailStaleInsuranceDossierRunsJob (root) sweeps each tenant with it.
# Kept in the action layer (not app/public) so the architecture fitness tests keep
# governing it; the sigil exposes it past enforce_privacy. See packwerk-boundaries.md.

module InsuranceDossierRuns
  # Recovers dossier runs stranded in an active state (#1103). GenerateJob
  # marks a run failed only from its own rescue, so a worker that dies
  # mid-render (OOM or SIGKILL: it holds up to Start::MAX_ITEMS items' photos
  # in memory) or a failed-status write that itself fails leaves the run in
  # `processing` for ever: the status page spins and never offers "Try again".
  # Mirrors LabelPrintRuns::FailStale (#985). Caller owns tenant context.
  #
  # A run is stale once it has not changed for STALE_AFTER. RecordProgress
  # bumps updated_at about twenty times per render, so a healthy run moves
  # well within the window. A stale run whose GenerateJob is still waiting or
  # running in Solid Queue (a queue backlog, or a very long render) is left
  # alone, however old: it is not stuck, only late.
  #
  # The write is a guarded UPDATE that re-checks the status and the cutoff, so
  # a run that finished after the candidate read is left alone.
  class FailStale < BaseAction
    include Broadcasting

    STALE_AFTER = 30.minutes

    # Returns the ids of the runs it failed.

    #: (?now: ActiveSupport::TimeWithZone) -> Dry::Monads::Success[Array[String]]
    def call(now: Time.current)
      # Steep reads TimeWithZone#- (Duration) as Float through the community
      # sigs; the result is a TimeWithZone at runtime.
      cutoff = now - STALE_AFTER #: ActiveSupport::TimeWithZone
      failed = stale(cutoff).pluck(:id).reject { |id| job_pending?(id) }.select { |id| failed?(id, cutoff, now) }
      Success(failed)
    end

    private

    #: (ActiveSupport::TimeWithZone cutoff) -> InsuranceDossierRun::ActiveRecord_Relation
    def stale(cutoff)
      InsuranceDossierRun.where(status: InsuranceDossierRun::ACTIVE, updated_at: ...cutoff)
    end

    # True when the run was failed (and the failed state pushed to its page).

    #: (String id, ActiveSupport::TimeWithZone cutoff, ActiveSupport::TimeWithZone now) -> bool
    def failed?(id, cutoff, now)
      updated = stale(cutoff).where(id:)
                             .update_all(status: "failed", finished_at: now, updated_at: now) # rubocop:disable Rails/SkipsModelValidations
      return false if updated.zero?

      run = InsuranceDossierRun.find_by(id:)
      broadcast_status(run) if run
      true
    end

    # Whether the run's GenerateJob is still waiting or running: an unfinished
    # Solid Queue job with no failed execution. A job that raised has a failed
    # execution, so its run counts as abandoned. The run id is a UUID, unique
    # across tenants, so matching it in the serialized arguments is exact.
    # Without Solid Queue (development's async adapter) there is no durable
    # queue to ask, so the job counts as gone. When the queue database can't
    # be read the answer is unknown: the run is left alone and the next sweep
    # tries again.

    #: (String id) -> bool
    def job_pending?(id)
      return false unless GenerateJob.queue_adapter_name == "solid_queue"

      SolidQueue::Job.where(class_name: GenerateJob.name, finished_at: nil)
                     .where.missing(:failed_execution)
                     .exists?(["arguments LIKE ?", "%#{SolidQueue::Job.sanitize_sql_like(id.to_s)}%"])
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.warn("[insurance] queue lookup failed for run=#{id}: #{e.class}: #{e.message}")
      true
    end
  end
end
