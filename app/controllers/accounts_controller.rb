# frozen_string_literal: true

class AccountsController < ApplicationController
  before_action :require_authenticated_user!
  # The global terms gate (#369) covers all of /account, deliberately: the wall's
  # single exit is "Sign out" (a product decision), so account management — incl.
  # the danger-zone delete, whose UI lives on this gated page — is not reachable
  # until the account accepts. No destroy exemption: it would be dead code (the
  # delete form can't be reached) and imply a delete-as-exit the wall doesn't offer.
  before_action :set_user

  # GET /account

  #: () -> untyped
  def show
    render Views::Accounts::Show.new(user: @user)
  end

  # PATCH/PUT /account

  #: () -> untyped
  def update
    if @user.update(account_params)
      redirect_to account_path, notice: t(".notice")
    else
      render Views::Accounts::Show.new(user: @user),
             status: :unprocessable_content
    end
  end

  # DELETE /account

  #: () -> untyped
  def destroy
    case Accounts::Delete.new.call(user: @user)
    in Dry::Monads::Success(_user_id)
      reset_session
      # Deletion may have dropped the tenant schema for the org subdomain we are
      # on, so a relative redirect would 404 in the elevator — always land the
      # signed-out user on the canonical apex root. A flash would be saved in this
      # host's session, which the apex never sees (#844), so the success notice
      # travels as an allow-listed key that WelcomeController turns into a toast.
      redirect_to deleted_notice_url, allow_other_host: true
    in Dry::Monads::Failure(:owns_shared_data)
      # Refused before any drop, so the current subdomain is intact.
      redirect_to account_path, alert: t(".shared_data")
    in Dry::Monads::Failure(:organization_became_shared)
      # Someone joined an org mid-deletion (#366). Same reason as above, but an
      # earlier org in the loop may already have dropped the current subdomain.
      redirect_with_failure("account_shared_data", t(".shared_data"))
    in Dry::Monads::Failure(_)
      # A partial multi-org teardown may have dropped the current subdomain;
      # fall back to the apex so the elevator doesn't 404.
      redirect_with_failure("account_delete_failed", t(".failure"))
    end
  end

  private

  #: () -> untyped
  def set_user
    @user = current_user
  end

  #: () -> String
  def deleted_notice_url
    host = apex_host
    host ? root_url(host:, notice: "account_deleted") : root_path(notice: "account_deleted")
  end

  # A failed delete: back to the account page with a flash alert while the
  # current subdomain still exists. Once a partial teardown has dropped it, the
  # user lands on the apex instead, and a flash saved in this host-only session
  # would never show there (#861). So the alert travels as an allow-listed key
  # (`/?alert=<key>`) that WelcomeController maps back to the same message (#844).

  #: (String key, String message) -> untyped
  def redirect_with_failure(key, message)
    return redirect_to(account_path, alert: message) unless current_subdomain_dropped?

    host = apex_host
    url = host ? root_url(host:, alert: key) : root_path(alert: key)
    redirect_to url, allow_other_host: true
  end

  #: () -> untyped
  def account_params
    params.expect(user: [:name])
  end
end
