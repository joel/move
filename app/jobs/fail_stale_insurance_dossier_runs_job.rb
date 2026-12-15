# frozen_string_literal: true

# Fails insurance dossier runs stranded in processing (#1103) so a worker that
# died mid-render (OOM, SIGKILL) can't leave the status page spinning for ever:
# the run turns failed and the page offers "Try again". Scheduled every 10
# minutes (config/recurring.yml), mirroring FailStaleLabelPrintRunsJob (#985).
# InsuranceDossierRun lives in each tenant schema, so this switches per
# Organization; InsuranceDossierRuns::FailStale owns the staleness window and
# the guarded write.
class FailStaleInsuranceDossierRunsJob < ApplicationJob
  #: () -> void
  def perform
    # TenantSweep skips a slug whose schema is already dropped (the
    # account-deletion race) so one ghost tenant can't starve the rest.
    TenantSweep.in_each_tenant { InsuranceDossierRuns::FailStale.new.call }
  end
end
