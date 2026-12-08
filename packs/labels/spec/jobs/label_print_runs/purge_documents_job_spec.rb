# frozen_string_literal: true

require "rails_helper"

RSpec.describe LabelPrintRuns::PurgeDocumentsJob do
  let(:run) { create(:label_print_run) }

  def attach_document(record)
    record.document.attach(io: StringIO.new("%PDF-1.4"), filename: "labels.pdf", content_type: "application/pdf")
    record.document.blob
  end

  def attachments_for(run_id)
    ActiveStorage::Attachment.where(record_type: "LabelPrintRun", record_id: run_id, name: "document")
  end

  # perform_now with retry_on's per-exception counter already at `executions`:
  # it is bumped when the error is handled, so 4 makes this the 5th and last attempt.
  def perform_attempt(run_id, executions:)
    job = described_class.new(run_id)
    job.exception_executions = { described_class::RETRYABLE_ERRORS.to_s => executions }
    job.perform_now
    job
  end

  it "retries the transient database errors, five attempts in all" do
    handled = described_class.rescue_handlers.map(&:first)

    expect(handled).to include(*described_class::RETRYABLE_ERRORS.map(&:name))
    job = described_class.new(run.id)
    allow(ActiveStorage::Blob).to receive(:where).and_raise(ActiveRecord::Deadlocked)
    allow(job).to receive(:retry_job)

    job.perform_now

    expect(job).to have_received(:retry_job)
  end

  it "deletes the attachment rows and purges the blob" do
    blob = attach_document(run)
    run.delete # the run row is gone; its committed attachment rows remain

    described_class.perform_now(run.id) # purge_later runs inline in test

    expect(attachments_for(run.id)).to be_empty
    expect(ActiveStorage::Blob.exists?(blob.id)).to be(false)
  end

  it "does nothing when the run has no document" do
    other_blob = attach_document(create(:label_print_run))

    expect { described_class.perform_now(run.id) }.not_to change(ActiveStorage::Attachment, :count)
    expect(ActiveStorage::Blob.exists?(other_blob.id)).to be(true)
  end

  it "does nothing when the run is gone" do
    expect { described_class.perform_now(SecureRandom.uuid) }.not_to raise_error
  end

  it "detaches the blobs for the abandoned-upload sweep once the retries run out (#1012)" do
    blob = attach_document(run)
    run.delete
    allow(ActiveStorage::Blob).to receive(:where).and_raise(ActiveRecord::Deadlocked)
    allow(Rails.error).to receive(:report)

    expect { perform_attempt(run.id, executions: 4) }.not_to raise_error

    expect(attachments_for(run.id)).to be_empty
    expect(Rails.error).to have_received(:report)
      .with(an_instance_of(ActiveRecord::Deadlocked), hash_including(handled: true))
    allow(ActiveStorage::Blob).to receive(:where).and_call_original
    expect(ActiveStorage::Blob.unattached.where(id: blob.id)).to exist
  end

  it "reports, without raising, when the fallback itself hits the database error" do
    attach_document(run)
    allow(ActiveStorage::Blob).to receive(:where).and_raise(ActiveRecord::Deadlocked)
    allow(ActiveStorage::Attachment).to receive(:where).and_raise(ActiveRecord::LockWaitTimeout)
    allow(Rails.error).to receive(:report)

    expect { perform_attempt(run.id, executions: 4) }.not_to raise_error

    expect(Rails.error).to have_received(:report).twice
  end

  it "lets a non-retryable error propagate" do
    allow(ActiveStorage::Attachment).to receive(:where).and_raise(ArgumentError)

    expect { described_class.perform_now(run.id) }.to raise_error(ArgumentError)
  end
end
