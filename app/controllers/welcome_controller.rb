# frozen_string_literal: true

class WelcomeController < ApplicationController
  # Cross-host notices (#844). Sessions are host-only (#280), so a flash set on an
  # org subdomain never reaches the apex. A flow that ends in a cross-host redirect
  # to the apex root instead passes a FIXED key (`/?notice=<key>`); the apex maps
  # it to a localized flash here. Allow-listed keys only, never free text, so the
  # param can't inject a message.
  CROSS_HOST_NOTICES = { "account_deleted" => "accounts.destroy.notice" }.freeze #: Hash[String, String]
  # Failure alerts for an account deletion that failed after a partial teardown
  # dropped the org subdomain the user was on (#861). The account still exists,
  # so unlike the notices these show whether or not the apex session is signed
  # in; the fixed texts claim nothing about a deleted account.
  CROSS_HOST_ALERTS = {
    "account_delete_failed" => "accounts.destroy.failure",
    "account_shared_data" => "accounts.destroy.shared_data"
  }.freeze #: Hash[String, String]

  before_action :consume_cross_host_message, only: :home

  #: () -> untyped
  def home
    # On an Organization subdomain the entry screen is the Move list (A1).
    return redirect_to(moves_path) if current_tenant && current_user

    render Views::Welcome::Home.new
  end

  private

  # One-shot: whatever the key, strip it with a redirect to the clean URL, so a
  # reload or a shared link doesn't replay the toast. Only a signed-out visitor
  # gets a notice: every notice key reports an account that no longer exists,
  # so a crafted link can't tell a signed-in user their account was deleted.
  # Alerts (CROSS_HOST_ALERTS) show to anyone: they report a failure.

  #: () -> void
  def consume_cross_host_message
    return unless params.key?(:notice) || params.key?(:alert)

    notice = CROSS_HOST_NOTICES[params[:notice].to_s]
    flash[:notice] = t(notice) if notice && current_user.nil?
    alert = CROSS_HOST_ALERTS[params[:alert].to_s]
    flash[:alert] = t(alert) if alert
    redirect_to root_path
  end
end
