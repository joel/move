# frozen_string_literal: true

require "rails_helper"

RSpec.describe "ReviewQueues" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  def pending_photo(box:, captured_at: Time.current, items: 1)
    media = create(:media, move:, box:, captured_at:)
    create_list(:item, items, move:, box:, source_media: media, review_state: "pending_review")
    media
  end

  describe "GET /moves/:move_id/review" do
    it "renders pending photos with box + room context and a pending-item count badge" do
      kitchen = create(:room, move:, name: "Kitchen")
      box = create(:box, move:, number: "3", room: kitchen)
      pending_photo(box:, items: 2)

      get move_review_path(move)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("review_queues.show.subtitle"))
      expect(response.body).to include("Box 003").and include("Kitchen")
      expect(response.body).to include(I18n.t("review_queues.show.pending_badge", count: 2))
    end

    it "orders photos newest-first across boxes (#687)" do
      pending_photo(box: create(:box, move:, number: "1"), captured_at: 1.hour.ago)
      pending_photo(box: create(:box, move:, number: "2"), captured_at: 5.days.ago)

      get move_review_path(move)

      expect(response.body.index("Box 001")).to be < response.body.index("Box 002")
    end

    it "links Review all and every tile into the queue-mode walk" do
      box = create(:box, move:, number: "1")
      media = pending_photo(box:)

      get move_review_path(move)

      href = move_box_review_photo_path(move, box, media, queue: "move")
      aggregate_failures do
        expect(response.body).to include(I18n.t("review_queues.show.review_all"))
        expect(response.body).to include(href)
        # #661: no prefetch opt-out — the review GET is side-effect-free (#660).
        expect(response.body).not_to include('data-turbo-prefetch="false"')
      end
    end

    it "renders the three-way toggle with To review active, and the pill on the gallery too" do
      get move_review_path(move)
      expect(response.body).to include(I18n.t("galleries.toggle.to_review"))
        .and include(I18n.t("galleries.toggle.photos"))
        .and include(I18n.t("galleries.toggle.groups"))

      get move_gallery_path(move)
      expect(response.body).to include(move_review_path(move))
    end

    it "shows the caught-up empty state once every item on a reviewable photo is confirmed" do
      box = create(:box, move:, number: "1")
      media = create(:media, move:, box:)
      create(:item, :confirmed, move:, box:, source_media: media)

      get move_review_path(move)

      expect(response.body).to include(I18n.t("review_queues.show.empty.caught_up_title"))
      expect(response.body).to include(I18n.t("review_queues.show.empty.caught_up_description"))
      expect(response.body).to include(move_gallery_path(move))
    end

    it "does not claim everything is reviewed while a photo-less pending item remains" do
      box = create(:box, move:, number: "1")
      media = create(:media, move:, box:)
      create(:item, :confirmed, move:, box:, source_media: media)
      # An unreviewed item the photo walk cannot resolve (no photo) — the entry
      # badges count it, so the caught-up copy must point at the item page.
      create(:item, move:, box:, review_state: "needs_correction")

      get move_review_path(move)

      expect(response.body).to include(I18n.t("review_queues.show.empty.caught_up_title"))
      expect(response.body).to include(
        I18n.t("review_queues.show.empty.caught_up_leftover", count: 1)
      )
    end

    it "surfaces leftover pending items even on a Move with no reviewable photo at all" do
      box = create(:box, move:, number: "1")
      # The badges count this photo-less pending item, so even the never-had-
      # photos branch must not say "nothing to review" (Codex review, PR #655).
      create(:item, move:, box:, review_state: "pending_review")

      get move_review_path(move)

      expect(response.body).to include(
        I18n.t("review_queues.show.empty.caught_up_leftover", count: 1)
      )
      expect(response.body).not_to include(I18n.t("review_queues.show.empty.title"))
    end

    describe "caught-up state with loose pending items (#1077)" do
      let(:box) { create(:box, move:, number: "1") }

      def item_link(item, **origin) = %(href="#{move_item_path(move, item, **origin)}")

      it "opens the oldest loose pending item, matching the box entry's order" do
        media = create(:media, move:, box:)
        create(:item, :confirmed, move:, box:, source_media: media)
        newer = create(:item, move:, box:, review_state: "pending_review", created_at: 1.hour.ago)
        oldest = create(:item, move:, box:, review_state: "needs_correction", created_at: 2.days.ago)

        get move_review_path(move)

        aggregate_failures do
          expect(response.body).to include(I18n.t("review_queues.show.empty.review_leftover"))
          expect(response.body).to include(item_link(oldest, from: "review_queue"))
          expect(response.body).not_to include(item_link(newer, from: "review_queue"))
          expect(response.body).to include(I18n.t("review_queues.show.empty.caught_up_leftover", count: 2))
        end
      end

      it "offers no item action when nothing is left pending" do
        media = create(:media, move:, box:)
        create(:item, :confirmed, move:, box:, source_media: media)

        get move_review_path(move)

        aggregate_failures do
          expect(response.body).to include(I18n.t("review_queues.show.empty.caught_up_description"))
          expect(response.body).not_to include(I18n.t("review_queues.show.empty.review_leftover"))
          expect(response.body).not_to include(I18n.t("review_queues.show.empty.view_leftover"))
        end
      end

      it "offers no item action while a photo is still pending (the walk covers it)" do
        pending_photo(box:)
        create(:item, move:, box:, review_state: "pending_review")

        get move_review_path(move)

        expect(response.body).not_to include(I18n.t("review_queues.show.empty.review_leftover"))
      end

      it "doesn't invite a viewer to resolve an item they can't edit (#1072)" do
        loose = create(:item, move:, box:, review_state: "pending_review")
        viewer = create(:user)
        create(:move_membership, move:, user: viewer, role: "viewer")
        stub_current_user(viewer)

        get move_review_path(move)

        aggregate_failures do
          expect(response.body).to include(I18n.t("review_queues.show.empty.view_leftover"))
          expect(response.body).to include(item_link(loose))
          expect(response.body).not_to include(I18n.t("review_queues.show.empty.review_leftover"))
          expect(response.body).to include(
            I18n.t("review_queues.show.empty.caught_up_leftover_read_only", count: 1)
          )
        end
      end

      it "doesn't invite an archived-Move member to resolve the item" do
        loose = create(:item, move:, box:, review_state: "pending_review")
        move.update!(status: "archived")

        get move_review_path(move)

        aggregate_failures do
          expect(response.body).to include(I18n.t("review_queues.show.empty.view_leftover"))
          expect(response.body).to include(item_link(loose))
          expect(response.body).not_to include(I18n.t("review_queues.show.empty.review_leftover"))
        end
      end
    end

    it "shows the nothing-to-review empty state when no photo ever produced an item" do
      get move_review_path(move)

      expect(response.body).to include(I18n.t("review_queues.show.empty.title"))
    end

    it "keeps the NEWEST photos when capped and says so (#687)" do
      stub_const("ReviewQueuesController::CAP", 1)
      pending_photo(box: create(:box, move:, number: "1"), captured_at: 10.days.ago)
      pending_photo(box: create(:box, move:, number: "2"), captured_at: 1.hour.ago)

      get move_review_path(move)

      aggregate_failures do
        expect(response.body).to include(I18n.t("review_queues.show.capped", count: 1))
        expect(response.body).to include("Box 002")
        expect(response.body).not_to include("Box 001")
      end
    end

    it "excludes a photo whose only pending item now lives in another box (co-location)" do
      box = create(:box, move:, number: "1")
      media = create(:media, move:, box:)
      create(:item, move:, box: create(:box, move:, number: "2"), source_media: media,
                    review_state: "pending_review")

      get move_review_path(move)

      # Opening that photo would confirm nothing, so it must not queue.
      expect(response.body).not_to include(I18n.t("review_queues.show.review_all"))
    end

    it "404s for a move outside the member's scope" do
      foreign = create(:move, created_by: create(:user), name: "Foreign")

      get move_review_path(foreign)

      expect(response).to have_http_status(:not_found)
    end
  end
end
