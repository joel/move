# frozen_string_literal: true

require "rails_helper"

# #1103: a dossier run whose GenerateJob worker died mid-render (OOM/SIGKILL)
# never leaves `processing` because only the job's own rescue marks it failed.
# The scheduled fail-stale sweep must recover it, as it already does for
# recognition and label-print runs.
RSpec.describe FailStaleInsuranceDossierRunsJob do
  let(:move) { create(:move) }
  let(:stale_at) { (InsuranceDossierRuns::FailStale::STALE_AFTER + 1.minute).ago }

  before { allow(Organization).to receive(:pluck).with(:slug).and_return([Apartment::Tenant.current]) }

  it "fails a dossier run stranded in processing when the scheduled sweeps run" do
    stranded = travel_to(2.hours.ago) { create(:insurance_dossier_run, :processing, move:) }

    recurring = YAML.load_file(Rails.root.join("config/recurring.yml")).fetch("production")
    sweeps = recurring.filter_map { |key, entry| entry["class"] if key.start_with?("fail_stale_") }
    sweeps.each { |klass| klass.constantize.perform_now }

    expect(stranded.reload.status).to eq("failed")
  end

  it "fails stranded runs per tenant and leaves fresh ones" do
    stranded = travel_to(stale_at) { create(:insurance_dossier_run, :processing, move:) }
    fresh = create(:insurance_dossier_run, :processing, move:)

    described_class.perform_now

    expect(stranded.reload.status).to eq("failed")
    expect(fresh.reload.status).to eq("processing")
  end

  it "skips a slug whose tenant schema is already dropped and still sweeps the rest" do
    allow(Organization).to receive(:pluck).with(:slug).and_return(["ghost-tenant", Apartment::Tenant.current])
    stranded = travel_to(stale_at) { create(:insurance_dossier_run, :processing, move:) }

    expect { described_class.perform_now }.not_to raise_error

    expect(stranded.reload.status).to eq("failed")
  end

  it "is scheduled in the production recurring config" do
    recurring = YAML.load_file(Rails.root.join("config/recurring.yml"))
    expect(recurring.dig("production", "fail_stale_insurance_dossier_runs", "class")).to eq(described_class.name)
  end
end
