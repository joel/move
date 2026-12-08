# frozen_string_literal: true

require "rails_helper"

RSpec.describe "/account" do
  let(:user) { create(:user, name: "Original Name") }

  before { stub_current_user(user) }

  it "renders the account page with the inline rename form and danger zone" do
    get account_url
    expect(response).to be_successful
    expect(response.body).to include("Danger zone")
    expect(response.body).to include("inline-edit") # rename toggle controller
    expect(response.body).to include('aria-label="Edit name"')
    expect(response.body).to include('aria-label="Account name"') # labelled inline field
    # No pending errors → the inline-edit form stays closed (Phlex drops the
    # false open-value, so Stimulus defaults to closed).
    expect(response.body).not_to include('data-inline-edit-open-value="true"')
  end

  it "re-opens the inline edit form with the error on a rejected name save (#383)" do
    # `name` has no model validation today, so force the failure render path; the
    # point is the rendered open-value, which must be the STRING "true" — Phlex
    # renders a Ruby `true` as a bare attribute, which Stimulus reads as false, so
    # the form would otherwise never reopen to show the error.
    allow(user).to receive(:update).and_wrap_original do |_orig, *|
      user.errors.add(:name, "is invalid")
      false
    end

    patch account_url, params: { user: { name: "x" } }

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include('data-inline-edit-open-value="true"')
    expect(response.body).to include("is invalid")
  end

  it "submits the delete form natively (turbo:false) with a Stimulus confirm" do
    # Deletion ends in a cross-host redirect Turbo won't follow; the form must
    # submit natively and confirm via the `confirm` controller, not turbo-confirm.
    get account_url
    expect(response.body).to include('data-turbo="false"')
    expect(response.body).to include('data-controller="confirm"')
    expect(response.body).to include("submit-&gt;confirm#confirm")
  end

  it "no longer exposes a separate edit route" do
    expect { edit_account_path }.to raise_error(NameError)
  end

  it "updates the account name" do
    patch account_url, params: { user: { name: "Updated Name", email: "ignored@example.com" } }
    expect(response).to redirect_to(account_url)
    user.reload
    expect(user.name).to eq("Updated Name")
    expect(user.email).not_to eq("ignored@example.com")
  end

  it "deletes the account, its organization membership and tenant" do
    # Reproduces the production 500: the organization_memberships FK has no
    # ON DELETE CASCADE, so a bare users DELETE was rejected (#fk_rails_57cf70d280).
    organization = create(:organization, slug: "acme")
    create(:organization_membership, :owner, organization: organization, user: user)
    allow(Apartment::Tenant).to receive(:drop)
    allow(Apartment::Tenant).to receive(:switch).and_yield
    allow(ActiveRecord::Base.connection).to receive(:schema_exists?).and_call_original
    allow(ActiveRecord::Base.connection).to receive(:schema_exists?).with("acme").and_return(true)

    expect do
      delete account_url
    end.to change(User, :count).by(-1)
       .and change(Organization, :count).by(-1)

    # Redirects to the canonical apex root, never the just-dropped subdomain. The
    # success notice rides along as an allow-listed key: the flash itself would be
    # saved in the subdomain's host-only session, which the apex never sees (#844).
    apex = Rails.application.config.action_mailer.default_url_options.fetch(:host)
    expect(response).to redirect_to("#{root_url(host: apex)}?notice=account_deleted")
    expect(Apartment::Tenant).to have_received(:drop).with("acme")
  end

  it "shows the deleted-account toast on the apex after the cross-host redirect (#844)" do
    create(:organization_membership, :owner, organization: create(:organization, slug: "acme"),
                                             user: user)
    allow(Apartment::Tenant).to receive(:drop)
    allow(Apartment::Tenant).to receive(:switch).and_yield
    apex = Rails.application.config.action_mailer.default_url_options.fetch(:host)

    stub_current_tenant("acme")
    host! "acme.#{apex}"
    delete account_url
    expect(URI(location = response.location).host).to eq(apex)

    # The apex is a different host with its own (empty) session: nothing carried
    # over but the URL. It maps the key to the flash and strips it from the URL.
    stub_current_user(nil)
    stub_current_tenant(nil)
    host! apex
    get location
    expect(response).to redirect_to(root_path)
    expect(flash[:notice]).to eq(I18n.t("accounts.destroy.notice"))

    follow_redirect!
    expect(response).to be_successful
    expect(response.body).to include(I18n.t("accounts.destroy.notice"))
  end

  it "redirects a failed delete to the apex when the current subdomain was dropped" do
    # Simulate a partial multi-org teardown: the action fails after the current
    # subdomain's tenant was already dropped, so a same-host redirect would 404.
    failing = instance_double(Accounts::Delete,
                              call: Dry::Monads::Result::Failure.new(:tenant_drop_failed))
    allow(Accounts::Delete).to receive(:new).and_return(failing)
    allow(ActiveRecord::Base.connection).to receive(:schema_exists?).and_call_original
    allow(ActiveRecord::Base.connection).to receive(:schema_exists?).with("gone-org").and_return(false)
    stub_current_tenant("gone-org") # current subdomain whose schema was dropped

    delete account_url

    apex = Rails.application.config.action_mailer.default_url_options.fetch(:host)
    expect(response).to redirect_to("#{root_url(host: apex)}?alert=account_delete_failed")
  end

  # #861 — the failure alert can't ride the subdomain's host-only flash; it
  # travels as an allow-listed key and the apex shows it.
  [[:tenant_drop_failed, "account_delete_failed", "accounts.destroy.failure"],
   [:organization_became_shared, "account_shared_data", "accounts.destroy.shared_data"]].each do |failure, key, message|
    it "shows the #{failure} alert on the apex after the cross-host fallback" do
      failing = instance_double(Accounts::Delete, call: Dry::Monads::Result::Failure.new(failure))
      allow(Accounts::Delete).to receive(:new).and_return(failing)
      allow(ActiveRecord::Base.connection).to receive(:schema_exists?).and_call_original
      allow(ActiveRecord::Base.connection).to receive(:schema_exists?).with("gone-org").and_return(false)
      apex = Rails.application.config.action_mailer.default_url_options.fetch(:host)
      stub_current_tenant("gone-org")
      host! "gone-org.#{apex}"

      delete account_url
      location = response.location
      expect(location).to eq("#{root_url(host: apex)}?alert=#{key}")
      expect(flash[:alert]).to be_nil # nothing saved in the dropped host's session

      stub_current_tenant(nil)
      host! apex
      get location
      expect(response).to redirect_to(root_path)
      follow_redirect!
      expect(response.body).to include(ERB::Util.html_escape(I18n.t(message)))
    end
  end

  it "explains a delete lost to a concurrent org join with the shared-data alert (#366)" do
    failing = instance_double(Accounts::Delete,
                              call: Dry::Monads::Result::Failure.new(:organization_became_shared))
    allow(Accounts::Delete).to receive(:new).and_return(failing)

    delete account_url

    expect(response).to redirect_to(account_path)
    expect(flash[:alert]).to eq(I18n.t("accounts.destroy.shared_data"))
  end

  it "requires authentication" do
    stub_current_user(nil)
    get account_url
    expect(response).to have_http_status(:unauthorized)
  end

  it "keeps the terms gate active on /account even for a non-member (no bypass)" do
    # Regression: the tenant-membership work must not let the GLOBAL terms gate be
    # skipped on non-tenant controllers. AccountsController isn't membership-gated,
    # so an account that hasn't accepted the current terms must still be sent to the
    # agreement wall — member of the current tenant or not. (Fresh user: the top-level
    # `before` accepts terms for `user`, so we need one that hasn't.)
    outsider = create(:user)
    stub_current_user(outsider, accept_terms: false)
    stub_current_tenant("acme")
    allow_any_instance_of(ApplicationController) # rubocop:disable RSpec/AnyInstance
      .to receive(:member_of_current_tenant?).and_call_original # non-member (no org row)

    get account_url

    expect(response).to redirect_to(agreement_path)
  end
end
