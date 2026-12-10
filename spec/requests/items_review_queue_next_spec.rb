# frozen_string_literal: true

require "rails_helper"

# #1082 — a loose pending item opened from the Move-wide review queue's
# caught-up state carries `from=review_queue`; once confirmed, its page offers
# a Next step back to the queue entry, which opens the next loose item or shows
# the caught-up state when none are left.
RSpec.describe "Item page Next step from the Move-wide review queue" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }
  let(:box) { create(:box, move:, number: "1") }
  let(:other_box) { create(:box, move:, number: "2") }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  def origin = { from: "review_queue" }
  def next_href = %(href="#{move_review_path(move, **origin)}")
  def placeholder = %(id="#{Components::Items::ReviewNext::ID}")

  def loose(name, box: self.box, created_at: Time.current)
    create(:item, move:, box:, name:, review_state: "pending_review", created_at:)
  end

  it "accepts the queue origin in the back link allow-list" do
    expect(Components::Items::BackLink.origin_params("review_queue", nil)).to eq(origin)
  end

  it "points the back link at the queue and holds Next back while the item is pending" do
    item = loose("Cable")

    get move_item_path(move, item, **origin)

    aggregate_failures do
      expect(response.body).to include(%(href="#{move_review_path(move)}"))
      expect(response.body).to include(I18n.t("items.show.back_to_review_queue"))
      expect(response.body).to include(placeholder)
      expect(response.body).not_to include(next_href)
    end
  end

  it "reveals the queue's Next in place when the Turbo save confirms the item" do
    item = loose("Cable")

    patch move_item_path(move, item, **origin), params: { item: { name: "Cable" } }, as: :turbo_stream

    aggregate_failures do
      expect(item.reload.review_state).to eq("confirmed")
      expect(response.body).to include(%(action="replace" target="#{Components::Items::ReviewNext::ID}"))
      expect(response.body).to include(next_href)
    end
  end

  it "walks queue entry → confirm → Next → the next loose item Move-wide" do
    first = loose("Cable", created_at: 2.minutes.ago)
    second = loose("Lamp", box: other_box, created_at: 1.minute.ago)

    get move_review_path(move)
    expect(response.body).to include(%(href="#{move_item_path(move, first, **origin)}"))

    patch move_item_path(move, first, **origin), params: { item: { name: "Cable" } }
    expect(response).to redirect_to(move_item_path(move, first, **origin))
    follow_redirect!
    expect(response.body).to include(next_href)

    get move_review_path(move, **origin)
    expect(response).to redirect_to(move_item_path(move, second, **origin))
    follow_redirect!
    expect(response.body).to include(placeholder)

    patch move_item_path(move, second, **origin), params: { item: { name: "Lamp" } }, as: :turbo_stream
    expect(response.body).to include(next_href)
  end

  it "returns the last item's Next to the queue's caught-up state" do
    media = create(:media, move:, box:)
    create(:item, :confirmed, move:, box:, source_media: media)
    last = loose("Cable")

    patch move_item_path(move, last, **origin), params: { item: { name: "Cable" } }
    follow_redirect!
    expect(response.body).to include(next_href)

    get move_review_path(move, **origin)

    aggregate_failures do
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("review_queues.show.empty.caught_up_title"))
      expect(response.body).to include(I18n.t("review_queues.show.empty.caught_up_description"))
      expect(response.body).not_to include(I18n.t("review_queues.show.empty.review_leftover"))
    end
  end

  it "shows the caught-up state even when the Move's loose items never had a photo" do
    last = loose("Cable")

    patch move_item_path(move, last, **origin), params: { item: { name: "Cable" } }
    get move_review_path(move, **origin)

    aggregate_failures do
      expect(response.body).to include(I18n.t("review_queues.show.empty.caught_up_title"))
      expect(response.body).not_to include(I18n.t("review_queues.show.empty.title"))
    end
  end

  it "renders the queue, not a redirect, when a photo is pending again" do
    media = create(:media, move:, box:)
    create(:item, move:, box:, source_media: media, review_state: "pending_review")
    loose("Cable")

    get move_review_path(move, **origin)

    expect(response).to have_http_status(:ok)
  end

  context "when the member can't edit the Move" do
    let(:viewer) { create(:user) }

    it "gives a viewer no Next and doesn't route a hand-crafted queue tag" do
      item = loose("Cable")
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)

      get move_review_path(move, **origin)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(%(href="#{move_item_path(move, item, **origin)}"))

      get move_item_path(move, item, **origin)
      expect(response.body).not_to include(placeholder)
    end

    it "gives an archived-Move member no Next" do
      item = loose("Cable")
      move.update!(status: "archived")

      get move_review_path(move, **origin)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(%(href="#{move_item_path(move, item, **origin)}"))

      get move_item_path(move, item, **origin)
      expect(response.body).not_to include(placeholder)
    end
  end
end
