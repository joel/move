require "rails_helper"

# #1074 — the box-detail Turbo re-render of the review badge after an unpack or
# restore must follow the same `reviewable` rule as the full page (#1070): a
# box with no reviewable photo shows the badge only while it has a pending item.
RSpec.describe "Unpacking review badge sync (#1074)" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }
  let(:badge_id) { Components::BoxReviewBadge::ID }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  def box_page_html(box)
    get move_box_path(move, box)
    response.body
  end

  def badge_on_page?(html) = Nokogiri::HTML(html).at_css("##{badge_id}") != nil

  # The streams whose payload renders the badge, paired with their target.
  def streamed_badges(stream_body)
    Nokogiri::HTML.fragment(stream_body).css("turbo-stream").filter_map do |stream|
      template = stream.at_css("template")
      next unless template&.inner_html&.include?(%(id="#{badge_id}"))

      { target: stream["target"], html: template.inner_html }
    end
  end

  context "when the box has no reviewable photo" do
    let(:box) { create(:box, :with_room, move:, status: "unpacking") }
    # Photo-less and pending: the only thing that makes the box reviewable.
    let!(:lamp) { create(:item, move:, box:, source_media: nil, name: "Lamp") }

    before do
      # Confirmed, so it never makes the box reviewable; keeps the box
      # unpacking after Lamp is unpacked (no #755 auto-complete).
      create(:item, :manual, move:, box:, name: "Fan")
    end

    it "removes the badge when the only pending item is unpacked" do
      expect(badge_on_page?(box_page_html(box))).to be(true)

      patch move_box_unpacking_remove_path(move, box, lamp, params: { origin: "box" }), as: :turbo_stream
      stream_body = response.body

      aggregate_failures do
        expect(badge_on_page?(box_page_html(box))).to be(false)
        # The stream must agree with the reloaded page: no "All reviewed" badge.
        expect(streamed_badges(stream_body)).to be_empty
        expect(stream_body).not_to include(I18n.t("boxes.show.review_complete"))
      end
    end

    it "brings the pending badge back when the item is restored after a reload" do
      lamp.update!(presence_state: "removed")
      page = box_page_html(box)
      expect(badge_on_page?(page)).to be(false)

      patch move_box_unpacking_restore_path(move, box, lamp, params: { origin: "box" }), as: :turbo_stream
      badges = streamed_badges(response.body)

      aggregate_failures do
        expect(badges).not_to be_empty
        expect(badges.pluck(:html).join)
          .to include(I18n.t("boxes.show.pending_review", count: 1))
        # Turbo silently ignores a missing target: the stream must address an
        # element the page actually rendered.
        expect(badges.map { |b| Nokogiri::HTML(page).at_css("##{b[:target]}") }).to all(be_a(Nokogiri::XML::Element))
      end
    end
  end

  context "when the box has a reviewable photo (regression)" do
    it "keeps the badge, turning it green, when the last pending item is unpacked" do
      box = create(:box, :with_room, move:, status: "unpacking")
      photo = create(:media, move:, box:)
      plates = create(:item, move:, box:, source_media: photo, name: "Plates")
      create(:item, move:, box:, source_media: photo, name: "Mugs", review_state: "confirmed")
      page = box_page_html(box)

      patch move_box_unpacking_remove_path(move, box, plates, params: { origin: "box" }), as: :turbo_stream
      badges = streamed_badges(response.body)

      aggregate_failures do
        expect(badges.pluck(:html).join).to include(I18n.t("boxes.show.review_complete"))
        expect(badges.map { |b| Nokogiri::HTML(page).at_css("##{b[:target]}") }).to all(be_a(Nokogiri::XML::Element))
        expect(badge_on_page?(box_page_html(box))).to be(true)
      end
    end
  end
end
