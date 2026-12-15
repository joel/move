# frozen_string_literal: true

require "rails_helper"

# #1078 — a loose pending item reached from a box's review entry carries
# `from=review`; once confirmed, its page offers the walk's Next step back to
# that entry, which routes on to the next loose item or ends at the box.
RSpec.describe "Item page Next step from a box's review walk" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }
  let(:box) { create(:box, move:) }
  let(:next_href) { %(href="#{move_box_review_path(move, box, from: "review")}") }
  let(:placeholder) { %(id="#{Components::Items::ReviewNext::ID}") }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  def loose(name, created_at: Time.current)
    create(:item, move:, box:, name:, review_state: "needs_correction", created_at:)
  end

  it "accepts the review origin in the back link allow-list" do
    expect(Components::Items::BackLink.origin_params("review", nil)).to eq(from: "review")
  end

  it "keeps the back link on the box and holds Next back while the item is pending" do
    item = loose("Cable")

    get move_item_path(move, item, from: "review")

    expect(response.body).to include(%(href="#{move_box_path(move, box)}"))
    expect(response.body).to include(placeholder)
    expect(response.body).not_to include(next_href)
  end

  it "reveals Next in place when the Turbo save confirms the item" do
    item = loose("Cable")

    patch move_item_path(move, item, from: "review"), params: { item: { name: "Cable" } }, as: :turbo_stream

    expect(item.reload.review_state).to eq("confirmed")
    expect(response.body).to include(%(action="remove" target="#{Views::Items::Show::CONFIRM_ID}"))
    expect(response.body).to include(%(action="replace" target="#{Components::Items::ReviewNext::ID}"))
    expect(response.body).to include(next_href)
  end

  it "threads the origin through the HTML fallback so Next survives the redirect" do
    item = loose("Cable")

    patch move_item_path(move, item, from: "review"), params: { item: { name: "Cable" } }

    expect(response).to redirect_to(move_item_path(move, item, from: "review"))
    follow_redirect!
    expect(response.body).to include(next_href)
    expect(response.body).to include(I18n.t("items.show.review_next"))
  end

  it "walks on from the entry to the next loose item, then ends at the box" do
    first = loose("Cable", created_at: 2.minutes.ago)
    second = loose("Lamp", created_at: 1.minute.ago)

    get move_box_review_path(move, box)
    expect(response).to redirect_to(move_item_path(move, first, from: "review"))

    patch move_item_path(move, first, from: "review"), params: { item: { name: "Cable" } }
    follow_redirect!
    expect(response.body).to include(next_href)

    get move_box_review_path(move, box, from: "review")
    expect(response).to redirect_to(move_item_path(move, second, from: "review"))

    patch move_item_path(move, second, from: "review"), params: { item: { name: "Lamp" } }
    get move_box_review_path(move, box, from: "review")
    expect(response).to redirect_to(move_box_path(move, box))
    expect(flash[:notice]).to eq(I18n.t("reviews.flash.nothing"))
  end

  it "ends a continued walk at the box, not on an already-reviewed photo" do
    media = create(:media, move:, box:)
    create(:item, move:, box:, source_media: media, name: "Sofa", review_state: "confirmed")

    get move_box_review_path(move, box, from: "review")

    expect(response).to redirect_to(move_box_path(move, box))
    expect(flash[:notice]).to eq(I18n.t("reviews.flash.nothing"))
  end

  it "keeps the plain entry's first-photo fallback" do
    media = create(:media, move:, box:)
    create(:item, move:, box:, source_media: media, name: "Sofa", review_state: "confirmed")

    get move_box_review_path(move, box)

    expect(response).to redirect_to(move_box_review_photo_path(move, box, media))
  end

  it "renders nothing new without the review origin" do
    item = loose("Cable")

    get move_item_path(move, item)
    expect(response.body).not_to include(placeholder)

    patch move_item_path(move, item), params: { item: { name: "Cable" } }, as: :turbo_stream
    expect(response.body).not_to include(Components::Items::ReviewNext::ID)
  end

  it "offers no Next to a viewer who can't confirm the item" do
    item = loose("Cable")
    viewer = create(:user)
    create(:move_membership, move:, user: viewer, role: "viewer")
    stub_current_user(viewer)

    get move_item_path(move, item, from: "review")

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(placeholder)
  end
end
