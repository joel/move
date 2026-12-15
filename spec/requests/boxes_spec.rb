require "rails_helper"

RSpec.describe "Boxes" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }

  before do
    stub_current_user(user)
    # Pretend we are on an Organization subdomain (the elevator does this in
    # real requests); Move data resolves against the public template here.
    stub_current_tenant("acme")
  end

  describe "GET /moves/:move_id/boxes" do
    it "renders the boxes grid with the move name and per-box data" do
      room = create(:room, move:, name: "Kitchen")
      create(:box, move:, number: "1", room:, status: "sealed")

      get move_boxes_path(move)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("My Boxes").and include(move.name)
      expect(response.body).to include("Kitchen").and include("Box 001")
    end

    it "renders the empty state when the move has no boxes" do
      get move_boxes_path(move)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("boxes.empty.title"))
    end

    it "counts needs_correction in the pending-review stat and links it to the review queue (#654)" do
      box = create(:box, move:, number: "1")
      media = create(:media, move:, box:)
      create(:item, move:, box:, source_media: media, review_state: "pending_review")
      create(:item, move:, box:, source_media: media, review_state: "needs_correction")

      get move_boxes_path(move)

      expect(response.body).to include(move_review_path(move))
      # Both unreviewed states count — the box badge's definition, now shared.
      expect(response.body).to include(">2</span>")
    end

    it "filters boxes by room" do
      kitchen = create(:room, move:, name: "Kitchen")
      bedroom = create(:room, move:, name: "Bedroom")
      create(:box, move:, number: "1", room: kitchen)
      create(:box, move:, number: "2", room: bedroom)

      get move_boxes_path(move, room_id: kitchen.id)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Kitchen")
      expect(response.body).not_to include("Box 002")
    end

    it "treats a malformed room_id as a cleared filter (no error)" do
      create(:box, move:, number: "1")

      get move_boxes_path(move, room_id: "not-a-uuid")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Box 001")
    end

    it "defaults to recency order so the newest box is first (#336)" do
      create(:box, move:, number: "5", created_at: 2.days.ago) # older
      create(:box, move:, number: "1") # created now → newer

      get move_boxes_path(move)

      # The newer box (Box 01) sorts above the older one despite its lower number.
      expect(response.body.index("Box 001")).to be < response.body.index("Box 005")
    end

    it "orders by box number ascending when ?sort=number" do
      create(:box, move:, number: "2")
      create(:box, move:, number: "1")

      get move_boxes_path(move, sort: "number")

      expect(response.body.index("Box 001")).to be < response.body.index("Box 002")
    end

    it "orders by weight (heaviest first, unweighed last) when ?sort=weight" do
      create(:box, move:, number: "1", weight_kg: 5)
      create(:box, move:, number: "2", weight_kg: 20)
      create(:box, move:, number: "3") # no weight → NULLS LAST

      get move_boxes_path(move, sort: "weight")

      body = response.body
      expect(body.index("Box 002")).to be < body.index("Box 001")
      expect(body.index("Box 001")).to be < body.index("Box 003")
    end

    it "orders by volume (largest first, dimensionless last) when ?sort=size" do
      create(:box, move:, number: "1", length_cm: 10, width_cm: 10, height_cm: 10) # 1000
      create(:box, move:, number: "2", length_cm: 20, width_cm: 20, height_cm: 20) # 8000
      create(:box, move:, number: "3") # no dimensions → NULLS LAST

      get move_boxes_path(move, sort: "size")

      body = response.body
      expect(body.index("Box 002")).to be < body.index("Box 001")
      expect(body.index("Box 001")).to be < body.index("Box 003")
    end

    it "falls back to the default order for an unknown ?sort=" do
      create(:box, move:, number: "1")

      get move_boxes_path(move, sort: "nonsense")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Box 001")
    end

    it "keeps the active sort when switching room filters" do
      kitchen = create(:room, move:, name: "Kitchen")
      create(:box, move:, number: "1", room: kitchen)

      get move_boxes_path(move, sort: "weight")

      # The room-filter chip links carry the non-default sort so it survives.
      expect(response.body).to include("room_id=#{kitchen.id}").and include("sort=weight")
    end

    it "carries the room filter on the Add box link (#923)" do
      kitchen = create(:room, move:, name: "Kitchen")

      get move_boxes_path(move, room_id: kitchen.id)

      expect(response.body).to include(%(href="#{new_move_box_path(move, room_id: kitchen.id)}"))
    end

    it "links Add box with no room when unfiltered (#923)" do
      get move_boxes_path(move)

      expect(response.body).to include(%(href="#{new_move_box_path(move)}"))
    end

    it "keeps the room filter chips when a filtered room has no boxes" do
      create(:room, move:, name: "Kitchen")
      empty_room = create(:room, move:, name: "Attic")
      create(:box, move:, number: "1", room: create(:room, move:, name: "Garage"))

      get move_boxes_path(move, room_id: empty_room.id)

      # The empty filtered result still offers the room chips to switch rooms:
      # the selected (empty) room and rooms with boxes, not other empty rooms.
      expect(response.body).to include("Garage").and include("Attic")
      expect(response.body).not_to include("Kitchen")
      expect(response.body).to include(I18n.t("boxes.empty.filtered_title"))
    end

    describe "room filter chips (#914)" do
      def chip_room_ids
        response.body.scan(/room_id=([0-9a-f-]{36})/).flatten.uniq
      end

      it "shows chips only for rooms holding a live box, busiest first" do
        kitchen = create(:room, move:, name: "Kitchen")
        bedroom = create(:room, move:, name: "Bedroom")
        empty = create(:room, move:, name: "Attic")
        gone = create(:room, move:, name: "Cellar")
        create(:box, move:, number: "1", room: kitchen)
        create(:box, move:, number: "2", room: bedroom)
        create(:box, move:, number: "3", room: bedroom)
        create(:box, move:, number: "4", room: gone).discard

        get move_boxes_path(move)

        expect(chip_room_ids).to eq([bedroom.id, kitchen.id])
        expect(chip_room_ids).not_to include(empty.id, gone.id)
      end

      it "keeps the selected room's chip even when it has no boxes" do
        kitchen = create(:room, move:, name: "Kitchen")
        empty = create(:room, move:, name: "Attic")
        create(:room, move:, name: "Cellar")
        create(:box, move:, number: "1", room: kitchen)

        get move_boxes_path(move, room_id: empty.id)

        expect(chip_room_ids).to contain_exactly(kitchen.id, empty.id)
      end
    end

    it "offers the duplicate control on a dimensioned card to an editor (#658)" do
      box = create(:box, :with_dimensions, move:, number: "1")

      get move_boxes_path(move)

      expect(response.body).to include(duplicate_move_box_path(move, box))
    end

    it "hides the duplicate control when the box has no dimensions to copy" do
      box = create(:box, move:, number: "1")

      get move_boxes_path(move)

      expect(response.body).not_to include(duplicate_move_box_path(move, box))
    end

    it "hides the duplicate control from a viewer" do
      box = create(:box, :with_dimensions, move:, number: "1")
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)

      get move_boxes_path(move)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(duplicate_move_box_path(move, box))
    end

    it "hides the duplicate control on an archived (read-only) move" do
      archived = create(:move, :archived, created_by: user)
      box = create(:box, :with_dimensions, move: archived, number: "1")

      get move_boxes_path(archived)

      expect(response.body).not_to include(duplicate_move_box_path(archived, box))
    end
  end

  describe "GET /moves/:move_id/boxes/new" do
    it "renders the add-box form" do
      get new_move_box_path(move)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("boxes.form.submit"))
    end

    it "still offers rooms with no boxes — a selection surface (#914)" do
      create(:room, move:, name: "Attic")

      get new_move_box_path(move)

      expect(response.body).to include("Attic")
    end

    it "redirects to the boxes home for an archived (read-only) move" do
      archived = create(:move, :archived, created_by: user)

      get new_move_box_path(archived)

      expect(response).to redirect_to(move_boxes_path(archived))
    end

    it "offers reuse-dimensions chips when the move has dimensioned boxes" do
      create_list(:box, 2, move:, length_cm: 40, width_cm: 30, height_cm: 25)

      get new_move_box_path(move)

      expect(response.body).to include(I18n.t("boxes.form.reuse_dimensions"))
      expect(response.body).to include("40 × 30 × 25 cm")
      expect(response.body).to include('data-dimension-presets-target="chip"')
    end

    it "omits the reuse-dimensions block when no box has dimensions" do
      create(:box, move:) # dimensionless

      get new_move_box_path(move)

      expect(response.body).not_to include(I18n.t("boxes.form.reuse_dimensions"))
    end

    # #923 — Add box from a room-filtered list remembers the room.
    describe "room carried from the boxes filter (#923)" do
      def room_value
        response.parsed_body.at_css("input[name='box[room_name]']")["value"]
      end

      def hidden_room_id
        response.parsed_body.at_css("input[type=hidden][name=room_id]")&.[]("value")
      end

      it "presets the Move's room and carries the filter" do
        kitchen = create(:room, move:, name: "Kitchen")

        get new_move_box_path(move, room_id: kitchen.id)

        expect(response).to have_http_status(:ok)
        expect(room_value).to eq("Kitchen")
        expect(hidden_room_id).to eq(kitchen.id)
        expect(response.body).to include(%(href="#{move_boxes_path(move, room_id: kitchen.id)}"))
      end

      it "ignores a room belonging to another Move" do
        foreign = create(:room, move: create(:move, created_by: user), name: "Attic")

        get new_move_box_path(move, room_id: foreign.id)

        expect(response).to have_http_status(:ok)
        expect(room_value).to be_blank
        expect(hidden_room_id).to be_nil
      end

      it "ignores an unknown or malformed room_id" do
        get new_move_box_path(move, room_id: "not-a-uuid")

        expect(response).to have_http_status(:ok)
        expect(room_value).to be_blank
        expect(hidden_room_id).to be_nil
      end

      it "renders a room-less form without a filter" do
        create(:room, move:, name: "Kitchen")

        get new_move_box_path(move)

        expect(room_value).to be_blank
        expect(hidden_room_id).to be_nil
      end
    end
  end

  describe "POST /moves/:move_id/boxes" do
    it "creates a box with an auto number and redirects" do
      expect do
        post move_boxes_path(move), params: { box: { room_name: "Kitchen" } }
      end.to change(move.boxes, :count).by(1)

      expect(response).to redirect_to(move_boxes_path(move))
      expect(move.boxes.last.room.name).to eq("Kitchen")
    end

    {
      room_name: ["Kit\u0000chen", ->(box) { box.room.name }, "Kitchen"],
      description: ["Win\u0000ter coats", ->(box) { box.description }, "Winter coats"],
      number: ["4\u00002", ->(box) { box.number }, "42"]
    }.each do |field, (raw, reader, stored)|
      it "strips a NUL byte from #{field} instead of returning a 500 (#1111)" do
        expect { post move_boxes_path(move), params: { box: { field => raw } } }
          .to change(move.boxes, :count).by(1)

        expect(reader.call(move.boxes.last)).to eq(stored)
        expect(response).to redirect_to(move_boxes_path(move))
      end
    end

    it "highlights the new box and offers a View link after create (#336)" do
      post move_boxes_path(move), params: { box: { room_name: "Kitchen" } }
      follow_redirect!

      box = move.boxes.order(:created_at).last
      expect(response.body).to include("box-added-highlight")
      expect(response.body).to include(I18n.t("boxes.index.view_box"))
      expect(response.body).to include(move_box_path(move, box))
    end

    it "re-renders the form with errors for an invalid number" do
      expect do
        post move_boxes_path(move), params: { box: { number: "A1" } }
      end.not_to change(Box, :count)

      expect(response).to have_http_status(:unprocessable_content)
    end

    # #1085 — "007" beside Box 7 would print a second #007 label.
    it "re-renders the form with a clear error for a number matching an existing box" do
      create(:box, move:, number: "7")

      expect do
        post move_boxes_path(move), params: { box: { number: "007" } }
      end.not_to change(Box, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(
        CGI.escapeHTML(I18n.t("activerecord.errors.models.box.attributes.number.duplicate_value", label: "007"))
      )
    end

    it "persists a description submitted with the form" do
      post move_boxes_path(move), params: { box: { room_name: "Kitchen", description: "Pots and pans" } }

      expect(move.boxes.last.description).to eq("Pots and pans")
    end

    it "refuses to create on an archived move" do
      archived = create(:move, :archived, created_by: user)

      expect do
        post move_boxes_path(archived), params: { box: {} }
      end.not_to change(Box, :count)

      expect(response).to redirect_to(move_boxes_path(archived))
    end

    # #923 — back to the room-filtered list, new box visible + highlighted.
    describe "returning to a room filter (#923)" do
      let!(:kitchen) { create(:room, move:, name: "Kitchen") }

      it "returns to the same filtered list with the new box highlighted" do
        post move_boxes_path(move), params: { room_id: kitchen.id, box: { room_name: "Kitchen" } }

        box = move.boxes.order(:created_at).last
        expect(box.room).to eq(kitchen)
        expect(response).to redirect_to(move_boxes_path(move, room_id: kitchen.id))
        follow_redirect!
        expect(response.body).to include("box-added-highlight").and include(move_box_path(move, box))
      end

      it "follows the box to its new room when the user changed it" do
        post move_boxes_path(move), params: { room_id: kitchen.id, box: { room_name: "Garage" } }

        garage = move.rooms.find_by!(name: "Garage")
        expect(response).to redirect_to(move_boxes_path(move, room_id: garage.id))
      end

      it "returns to the unfiltered list when the room was cleared" do
        post move_boxes_path(move), params: { room_id: kitchen.id, box: { room_name: "" } }

        expect(response).to redirect_to(move_boxes_path(move))
      end

      it "ignores a foreign room_id filter" do
        foreign = create(:room, move: create(:move, created_by: user), name: "Kitchen")

        post move_boxes_path(move), params: { room_id: foreign.id, box: { room_name: "Kitchen" } }

        expect(response).to redirect_to(move_boxes_path(move))
      end

      it "keeps the filter on the re-rendered form after a validation error" do
        post move_boxes_path(move), params: { room_id: kitchen.id, box: { number: "A1", room_name: "Kitchen" } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(%(name="room_id" value="#{kitchen.id}"))
      end
    end
  end

  # #658 — one-tap "next box of the same size" from the box card.
  describe "POST /moves/:move_id/boxes/:id/duplicate" do
    it "creates a new box with the source's dimensions and redirects to the index" do
      source = create(:box, move:, number: "1",
                            length_cm: 40, width_cm: 30, height_cm: 25,
                            description: "Pots and pans",
                            room: create(:room, move:, name: "Kitchen"))

      expect do
        post duplicate_move_box_path(move, source)
      end.to change(move.boxes, :count).by(1)

      box = move.boxes.order(:created_at).last
      aggregate_failures do
        expect(response).to redirect_to(move_boxes_path(move))
        expect(box.number).to eq("2")
        expect([box.length_cm, box.width_cm, box.height_cm]).to eq([40, 30, 25])
        # Only the size carries over — the duplicate starts empty.
        expect(box.room).to be_nil
        expect(box.description).to be_nil
      end
    end

    it "highlights the duplicate and offers a View link on the index (#336 UX)" do
      source = create(:box, move:, number: "1", length_cm: 40, width_cm: 30, height_cm: 25)

      post duplicate_move_box_path(move, source)
      follow_redirect!

      box = move.boxes.order(:created_at).last
      expect(response.body).to include("box-added-highlight")
      expect(response.body).to include(I18n.t("boxes.index.view_box"))
      expect(response.body).to include(move_box_path(move, box))
    end

    it "refuses to duplicate on an archived move" do
      archived = create(:move, :archived, created_by: user)
      source = create(:box, move: archived, number: "1")

      expect do
        post duplicate_move_box_path(archived, source)
      end.not_to change(Box, :count)

      expect(response).to redirect_to(move_boxes_path(archived))
    end

    it "returns 404 for a box that belongs to another move" do
      other_move = create(:move, created_by: user)
      foreign = create(:box, move: other_move, number: "1")

      expect do
        post duplicate_move_box_path(move, foreign)
      end.not_to change(Box, :count)

      expect(response).to have_http_status(:not_found)
    end

    it "forbids a viewer from duplicating (403)" do
      source = create(:box, move:, number: "1")
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)

      expect do
        post duplicate_move_box_path(move, source)
      end.not_to change(move.boxes, :count)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET /moves/:move_id/boxes/:id" do
    it "renders the box detail with identity, dimensions and volume" do
      box = create(:box, :with_dimensions, move:, number: "1",
                                           room: create(:room, move:, name: "Kitchen"))

      get move_box_path(move, box)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Box #001").and include("Kitchen")
      expect(response.body).to include("40 × 30 × 25 cm").and include("0.030 m³")
    end

    it "links an item-backed gallery photo to its review, prefetch allowed" do
      box = create(:box, move:, number: "1")
      reviewable = create(:media, move:, box:)
      create(:item, move:, box:, source_media: reviewable, name: "Lamp")
      empty_photo = create(:media, move:, box:) # no items → absent from the review walk

      get move_box_path(move, box)

      # #162 — item-backed photo links to review; an item-less photo must NOT link
      # (would render a "Photo 1 of 0" dead end). #661: the review GET is
      # side-effect-free (#660), so the old prefetch opt-out is gone.
      expect(response.body).to include(%(href="#{move_box_review_photo_path(move, box, media_id: reviewable.id)}"))
      expect(response.body).not_to include('data-turbo-prefetch="false"')
      expect(response.body).not_to include(move_box_review_photo_path(move, box, media_id: empty_photo.id))
    end

    it "shows a photo card with its item names as chips, and a placeholder card for a photo-less manual item" do
      box = create(:box, move:, number: "1")
      photo = create(:media, move:, box:)
      create(:item, move:, box:, source_media: photo, name: "Coffee maker")
      create(:item, :manual, move:, box:, name: "Reading glasses") # no source photo → placeholder card

      get move_box_path(move, box)

      aggregate_failures do
        expect(response.body).to include(I18n.t("boxes.contents.title"))
        expect(response.body).to include("Coffee maker") # chip inside the photo card
        # The manual item is its own placeholder card linking to the item detail.
        expect(response.body).to include("Reading glasses")
        expect(response.body).to include(I18n.t("boxes.contents.added_manually"))
      end
    end

    it "renders an item moved in from another box (foreign source photo) as its own card" do
      box = create(:box, move:, number: "1")
      other = create(:box, move:, number: "2")
      foreign_photo = create(:media, move:, box: other)
      # Items::Move keeps the original source_media_id (a photo in `other`), so the
      # item's source photo is not among this box's media — it must still show here.
      create(:item, move:, box:, source_media: foreign_photo, name: "Relocated drill")

      get move_box_path(move, box)

      expect(response.body).to include("Relocated drill")
      expect(response.body).not_to include(I18n.t("boxes.contents.empty_title"))
    end

    it "shows a review-state chip on an unreviewed standalone (manual) item card" do
      box = create(:box, move:, number: "1")
      create(:item, move:, box:, name: "Loose cable", review_state: "needs_correction") # manual, no photo

      get move_box_path(move, box)

      expect(response.body).to include(I18n.t("items.state.needs_correction"))
    end

    it "keeps an AI-generated item image out of the review walk (#416)" do
      box = create(:box, move:, number: "1")
      generated = create(:media, move:, box:, captured_via: "generated")
      create(:item, :manual, move:, box:, source_media: generated, name: "Brass lamp")

      get move_box_path(move, box)

      # The generated photo never had recognition, so it must not link into review
      # nor flip the box to a reviewed state.
      expect(response.body).not_to include(move_box_review_photo_path(move, box, media_id: generated.id))
      expect(response.body).not_to include(I18n.t("boxes.show.review_complete"))
    end

    it "renders a generated-image item through its own card linking to the item detail (#416)" do
      box = create(:box, move:, number: "1")
      generated = create(:media, move:, box:, captured_via: "generated")
      item = create(:item, :manual, move:, box:, source_media: generated, name: "Brass lamp")

      get move_box_path(move, box)

      # Not a gallery photo card — the item's own ItemCard, with a working detail link.
      expect(response.body).to include(Components::Boxes::ItemCard.dom_id(item))
      expect(response.body).to include(%(href="#{move_item_path(move, item)}"))
    end

    it "shows the generating state (no generate button) for an item with a fresh claim (#416)" do
      move.update!(image_provider: "fake") # image-ready, so the button would otherwise show
      box = create(:box, move:, number: "1")
      create(:item, :manual, move:, box:, name: "Lamp", image_generating_at: Time.current)

      get move_box_path(move, box)

      expect(response.body).to include(I18n.t("boxes.contents.generating"))
      expect(response.body).not_to include(I18n.t("boxes.contents.generate"))
    end

    it "gates the generate button by role via data-editable (one broadcast, role-safe) (#416)" do
      move.update!(image_provider: "fake")
      box = create(:box, move:, number: "1")
      create(:item, :manual, move:, box:, name: "Lamp")

      get move_box_path(move, box)

      # Editor: the surface is data-editable=true and the button rides in an
      # .editable-only wrapper (CSS shows it here, hides it for a read-only viewer).
      aggregate_failures do
        expect(response.body).to include('data-editable="true"')
        expect(response.body).to include("editable-only")
        expect(response.body).to include(I18n.t("boxes.contents.generate"))
      end
    end

    it "marks the box surface read-only for a viewer so CSS hides the generate button (#416)" do
      move.update!(image_provider: "fake")
      box = create(:box, move:, number: "1")
      create(:item, :manual, move:, box:, name: "Lamp")
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)

      get move_box_path(move, box)

      # data-editable=false → the .editable-only generate button is CSS-hidden, and
      # the route stays guarded by require_writable_move! regardless.
      expect(response.body).to include('data-editable="false"')
    end

    it "links a settled orphaned photo (failed) to recovery, but not one still in flight" do
      box = create(:box, move:, number: "1")
      failed = create(:media, move:, box:)
      create(:recognition_run, :failed, move:, box:, media: failed)
      in_flight = create(:media, move:, box:)
      create(:recognition_run, :processing, move:, box:, media: in_flight)

      get move_box_path(move, box)

      expect(response.body).to include(%(href="#{move_box_recovery_photo_path(move, box, media_id: failed.id)}"))
      expect(response.body).not_to include(move_box_recovery_photo_path(move, box, media_id: in_flight.id))
    end

    it "does not mark a photo recoverable once its recognized item moved to another box" do
      box = create(:box, move:, number: "1")
      other = create(:box, move:, number: "9")
      photo = create(:media, move:, box:)
      create(:recognition_run, :failed, move:, box:, media: photo)
      # Item recognized from this photo but now living in another box (source_media
      # is stable across the move) — the photo is not orphaned.
      create(:item, move:, box: other, source_media: photo, name: "Lamp")

      get move_box_path(move, box)

      expect(response.body).not_to include(move_box_recovery_photo_path(move, box, media_id: photo.id))
    end

    it "does not mark a conflict-only photo (suggestions, no item) as recoverable" do
      box = create(:box, move:, number: "1")
      photo = create(:media, move:, box:)
      run = create(:recognition_run, :succeeded, move:, box:, media: photo)
      create(:recognition_suggestion, :conflict, move:, box:, media: photo, recognition_run: run)

      get move_box_path(move, box)

      expect(response.body).not_to include(move_box_recovery_photo_path(move, box, media_id: photo.id))
    end

    # #891 — a conflict-only photo is neither reviewable (no item) nor recoverable
    # (it has suggestions); it must still link to its review page, where an editor
    # retakes or deletes it.
    it "links a conflict-only photo to its review page, which carries retake and delete" do
      box = create(:box, move:, number: "1", status: "packing")
      existing = create(:item, move:, box:, name: "Lamp", review_state: "confirmed")
      photo = create(:media, move:, box:)
      run = create(:recognition_run, :succeeded, move:, box:, media: photo)
      create(:recognition_suggestion, :conflict, move:, box:, media: photo, recognition_run: run, item: existing)

      get move_box_path(move, box)

      review_path = move_box_review_photo_path(move, box, media_id: photo.id)
      tile = response.parsed_body.at_css("##{Components::Boxes::PhotoCard.dom_id(photo)}")
      expect(tile.name).to eq("a")
      expect(tile["href"]).to eq(review_path)

      get review_path

      page = response.parsed_body
      expect(page.at_css(%(form[action="#{move_box_review_retake_photo_path(move, box, photo)}"]))).to be_present
      expect(page.at_css(%(form[action="#{move_box_review_photo_path(move, box, photo)}"] input[name="_method"][value="delete"]))).to be_present
    end

    # #881 — "Same item" leaves the run's suggestion (now accepted) but no item of
    # the photo's own; the tile must keep its way to the review page.
    it "still links the photo to its review page after its conflict is settled as the same item" do
      box = create(:box, move:, number: "1", status: "packing")
      existing = create(:item, move:, box:, name: "Lamp", review_state: "confirmed")
      photo = create(:media, move:, box:)
      run = create(:recognition_run, :succeeded, move:, box:, media: photo)
      create(:recognition_suggestion, move:, box:, media: photo, recognition_run: run, item: existing,
                                      state: "accepted")

      get move_box_path(move, box)

      tile = response.parsed_body.at_css("##{Components::Boxes::PhotoCard.dom_id(photo)}")
      expect(tile["href"]).to eq(move_box_review_photo_path(move, box, media_id: photo.id))
    end

    it "does not link a photo whose conflict was only on an older run" do
      box = create(:box, move:, number: "1")
      photo = create(:media, move:, box:)
      old_run = create(:recognition_run, :succeeded, move:, box:, media: photo, created_at: 1.hour.ago)
      create(:recognition_suggestion, :conflict, move:, box:, media: photo, recognition_run: old_run)
      create(:recognition_run, :processing, move:, box:, media: photo)

      get move_box_path(move, box)

      expect(response.body).not_to include(move_box_review_photo_path(move, box, media_id: photo.id))
    end

    # #899 — a re-scan after a conflict supersedes the older run's suggestions. If
    # it settles with nothing to act on (failed, or zero detections), the photo is
    # orphaned again and its tile must route to recovery, not dead-end.
    {
      "fails" => { status: "failed" },
      "finds no objects" => { status: "succeeded" }
    }.each do |outcome, run_attrs|
      it "links a conflict-only photo to recovery once its re-scan #{outcome}" do
        box = create(:box, move:, number: "1", status: "packing")
        existing = create(:item, move:, box:, name: "Lamp", review_state: "confirmed")
        photo = create(:media, move:, box:)
        old_run = create(:recognition_run, :succeeded, move:, box:, media: photo, created_at: 1.hour.ago)
        create(:recognition_suggestion, :conflict, move:, box:, media: photo, recognition_run: old_run,
                                                   item: existing)
        create(:recognition_run, move:, box:, media: photo, **run_attrs)

        get move_box_path(move, box)

        recovery_path = move_box_recovery_photo_path(move, box, media_id: photo.id)
        tile = response.parsed_body.at_css("##{Components::Boxes::PhotoCard.dom_id(photo)}")
        expect(tile.name).to eq("a")
        expect(tile["href"]).to eq(recovery_path)

        # The recovery page agrees (Media#orphaned?) instead of bouncing back.
        get recovery_path
        expect(response).to have_http_status(:ok)
      end

      # #904 — only the photo's LATEST run decides whether it is settled (same rule
      # as Media#recognition_in_flight?, #871): an older run stuck in flight (a lost
      # job) is superseded and must not keep a recoverable photo's tile a dead end.
      it "links to recovery when an older run is stuck in flight and the latest re-scan #{outcome}" do
        box = create(:box, move:, number: "1", status: "packing")
        existing = create(:item, move:, box:, name: "Lamp", review_state: "confirmed")
        photo = create(:media, move:, box:)
        create(:recognition_run, :processing, move:, box:, media: photo, created_at: 2.hours.ago)
        conflict_run = create(:recognition_run, :succeeded, move:, box:, media: photo, created_at: 1.hour.ago)
        create(:recognition_suggestion, :conflict, move:, box:, media: photo, recognition_run: conflict_run,
                                                   item: existing)
        create(:recognition_run, move:, box:, media: photo, **run_attrs)

        get move_box_path(move, box)

        recovery_path = move_box_recovery_photo_path(move, box, media_id: photo.id)
        tile = response.parsed_body.at_css("##{Components::Boxes::PhotoCard.dom_id(photo)}")
        expect(tile.name).to eq("a")
        expect(tile["href"]).to eq(recovery_path)

        get recovery_path
        expect(response).to have_http_status(:ok)
      end
    end

    it "does not link to recovery while the photo's latest run is in flight, even after a failed one" do
      box = create(:box, move:, number: "1")
      photo = create(:media, move:, box:)
      create(:recognition_run, :failed, move:, box:, media: photo, created_at: 1.hour.ago)
      create(:recognition_run, move:, box:, media: photo) # queued

      get move_box_path(move, box)

      expect(response.body).not_to include(move_box_recovery_photo_path(move, box, media_id: photo.id))
    end

    it "badges a gallery photo whose every item is unpacked, but not one with an in-box item" do
      box = create(:box, move:, number: "1", status: "unpacking")
      all_unpacked = create(:media, move:, box:)
      create(:item, move:, box:, source_media: all_unpacked, presence_state: "removed")
      still_packed = create(:media, move:, box:)
      create(:item, move:, box:, source_media: still_packed, presence_state: "removed")
      create(:item, move:, box:, source_media: still_packed, presence_state: "in_box")

      get move_box_path(move, box)

      # The all-unpacked photo carries the badge; the one with a still-in-box item
      # does not (the gallery renders one badge → one occurrence).
      expect(response.body).to include(I18n.t("boxes.gallery.unpacked"))
      expect(response.body.scan(I18n.t("boxes.gallery.unpacked")).size).to eq(1)
    end

    it "shows no unpacked badge while the box is still packing" do
      box = create(:box, move:, number: "1", status: "packing")
      photo = create(:media, move:, box:)
      create(:item, move:, box:, source_media: photo, presence_state: "removed")

      get move_box_path(move, box)

      expect(response.body).not_to include(I18n.t("boxes.gallery.unpacked"))
    end

    it "does not badge a photo whose sourced item moved to another box and is still packed" do
      box = create(:box, move:, number: "1", status: "unpacking")
      other = create(:box, move:, number: "2")
      photo = create(:media, move:, box:)
      create(:item, move:, box:, source_media: photo, presence_state: "removed")
      # Sibling from the same photo moved out (box_id changes, source_media_id stays)
      # and is still in_box there — the photo is NOT fully unpacked.
      create(:item, move:, box: other, source_media: photo, presence_state: "in_box")

      get move_box_path(move, box)

      expect(response.body).not_to include(I18n.t("boxes.gallery.unpacked"))
    end
  end

  describe "GET /moves/:move_id/boxes/:id — box-to-box nav (#694)" do
    it "links the numeric-order neighbours from a middle box" do
      box1 = create(:box, move:, number: "1")
      box2 = create(:box, move:, number: "2")
      box3 = create(:box, move:, number: "3")

      get move_box_path(move, box2)

      expect(response.body)
        .to include(%(href="#{move_box_path(move, box1)}" aria-label="#{I18n.t("boxes.show.nav.previous")}"))
      expect(response.body)
        .to include(%(href="#{move_box_path(move, box3)}" aria-label="#{I18n.t("boxes.show.nav.next")}"))
    end

    it "walks numerically, not lexically (the ::bigint cast guard)" do
      box2 = create(:box, move:, number: "2")
      box9 = create(:box, move:, number: "9")
      box10 = create(:box, move:, number: "10")

      get move_box_path(move, box9)

      # Lexically "10" < "9", which would flip both neighbours.
      expect(response.body)
        .to include(%(href="#{move_box_path(move, box2)}" aria-label="#{I18n.t("boxes.show.nav.previous")}"))
      expect(response.body)
        .to include(%(href="#{move_box_path(move, box10)}" aria-label="#{I18n.t("boxes.show.nav.next")}"))
    end

    it "disables the ends of the walk without dropping the arrows or their labels" do
      box1 = create(:box, move:, number: "1")
      create(:box, move:, number: "2")

      get move_box_path(move, box1)

      # The start of the walk: no prev LINK, but a labelled disabled span in its
      # place (the boundary stays perceivable to assistive tech); next stays a link.
      expect(response.body).not_to match(/<a [^>]*aria-label="#{I18n.t("boxes.show.nav.previous")}"/)
      expect(response.body)
        .to match(/<span [^>]*aria-disabled="true" aria-label="#{I18n.t("boxes.show.nav.previous")}"/)
      expect(response.body).to match(/<a [^>]*aria-label="#{I18n.t("boxes.show.nav.next")}"/)
    end

    it "skips a discarded box in the walk" do
      box1 = create(:box, move:, number: "1")
      box2 = create(:box, move:, number: "2")
      box3 = create(:box, move:, number: "3")
      box2.discard

      get move_box_path(move, box1)

      expect(response.body)
        .to include(%(href="#{move_box_path(move, box3)}" aria-label="#{I18n.t("boxes.show.nav.next")}"))
      expect(response.body).not_to include("#002")
    end

    it "lists every box in numeric order in the jump select, current one selected" do
      box2 = create(:box, move:, number: "2")
      create(:box, move:, number: "10")
      create(:box, move:, number: "1")

      get move_box_path(move, box2)

      options = response.body.scan(%r{<option[^>]*>(#\d+)</option>}).flatten
      expect(options).to eq(["#001", "#002", "#010"])
      expect(response.body).to include(%(<option value="#{box2.id}" selected>))
    end

    it "hides the nav entirely when the move has a single box" do
      box = create(:box, move:, number: "1")

      get move_box_path(move, box)

      expect(response.body).not_to include(%(aria-label="#{I18n.t("boxes.show.nav.label")}"))
      expect(response.body).not_to include(jump_move_boxes_path(move))
    end

    it "keeps cast-tied numbers distinguishable in the jump select" do
      # "1" and "01" both pass the string numericality and both cast to 1 —
      # padding both to "#001" would render two indistinguishable options, so
      # tied numbers fall back to their raw stored strings.
      create(:box, move:, number: "1")
      create(:box, move:, number: "01")
      box2 = create(:box, move:, number: "2")

      get move_box_path(move, box2)

      options = response.body.scan(%r{<option[^>]*>(#\d+)</option>}).flatten
      expect(options).to contain_exactly("#1", "#01", "#002")
    end

    it "renders nothing when the current box has vanished from the walk (concurrent discard)" do
      # set_box and the walk pluck are separate queries; a box discarded between
      # them (reload is unscoped on the stream path) must hide the nav, not
      # fabricate the first box's neighbours from a nil index.
      box = create(:box, move:, number: "1")
      other = create(:box, move:, number: "2")

      html = Components::Boxes::NeighbourNav.new(
        move:, box:, boxes: [[other.id, other.number], [SecureRandom.uuid, "3"]]
      ).call

      expect(html).to eq("")
    end
  end

  describe "GET /moves/:move_id/boxes/jump" do
    it "redirects to the chosen box" do
      box = create(:box, move:, number: "1")

      get jump_move_boxes_path(move, id: box.id)

      expect(response).to redirect_to(move_box_path(move, box))
    end

    it "404s on a box from another move" do
      other_move = create(:move, created_by: user)
      foreign = create(:box, move: other_move, number: "1")

      get jump_move_boxes_path(move, id: foreign.id)

      expect(response).to have_http_status(:not_found)
    end

    it "404s on a discarded box" do
      box = create(:box, move:, number: "1")
      box.discard

      get jump_move_boxes_path(move, id: box.id)

      expect(response).to have_http_status(:not_found)
    end

    it "400s when the id is missing" do
      get jump_move_boxes_path(move)

      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "GET /moves/:move_id/boxes/:id/edit" do
    it "excludes the edited box's own size from the reuse-dimensions chips" do
      edited = create(:box, move:, number: "1", length_cm: 99, width_cm: 99, height_cm: 99)
      create(:box, move:, number: "2", length_cm: 40, width_cm: 30, height_cm: 25)
      create(:box, move:, number: "3", length_cm: 40, width_cm: 30, height_cm: 25)

      get edit_move_box_path(move, edited)

      expect(response.body).to include("40 × 30 × 25 cm")
      expect(response.body).not_to include("99 × 99 × 99 cm")
    end
  end

  describe "PATCH /moves/:move_id/boxes/:id" do
    it "updates the box and redirects to its detail" do
      box = create(:box, move:, number: "1")

      patch move_box_path(move, box), params: { box: { weight_kg: 9, room_name: "Garage" } }

      expect(response).to redirect_to(move_box_path(move, box))
      expect(box.reload.weight_kg).to eq(9)
      expect(box.room.name).to eq("Garage")
    end

    it "strips NUL bytes from the edited text fields instead of returning a 500 (#1111)" do
      box = create(:box, move:, number: "1")

      patch move_box_path(move, box), params: {
        box: { number: "4\u00002", room_name: "Gar\u0000age", description: "To\u0000ols" }
      }

      expect(response).to redirect_to(move_box_path(move, box))
      expect(box.reload).to have_attributes(number: "42", description: "Tools")
      expect(box.room.name).to eq("Garage")
    end

    it "re-renders the form with errors for an invalid number" do
      box = create(:box, move:, number: "1")

      patch move_box_path(move, box), params: { box: { number: "A1" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(box.reload.number).to eq("1")
    end

    it "re-renders the form with a clear error when renumbering onto an existing box (#1085)" do
      create(:box, move:, number: "7")
      box = create(:box, move:, number: "8")

      patch move_box_path(move, box), params: { box: { number: "07" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(
        CGI.escapeHTML(I18n.t("activerecord.errors.models.box.attributes.number.duplicate_value", label: "007"))
      )
      expect(box.reload.number).to eq("8")
    end

    it "updates the description" do
      box = create(:box, move:, number: "1", description: "Old")

      patch move_box_path(move, box), params: { box: { description: "New summary" } }

      expect(box.reload.description).to eq("New summary")
    end
  end

  describe "DELETE /moves/:move_id/boxes/:id" do
    it "soft-deletes the box (cascading its items) and lands on the boxes home with a toast" do
      box = create(:box, move:, number: "1")
      create(:item, move:, box:, name: "Lamp")

      delete move_box_path(move, box)

      expect(response).to redirect_to(move_boxes_path(move))
      expect(flash[:notice]).to eq(I18n.t("boxes.destroy.deleted", number: box.padded_number))
      expect(Box.find_by(id: box.id)).to be_nil           # gone from the default (kept) scope
      expect(Box.with_discarded.find(box.id)).to be_discarded
      expect(move.items.find_by(name: "Lamp")).to be_nil  # the item was discarded with it
    end

    it "is blocked for a viewer (403, box untouched)" do
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      box = create(:box, move:, number: "1")
      stub_current_user(viewer)

      delete move_box_path(move, box)

      expect(response).to have_http_status(:forbidden)
      expect(box.reload).not_to be_discarded
    end

    it "is blocked on an archived move (redirect, box untouched)" do
      archived = create(:move, :archived, created_by: user)
      box = create(:box, move: archived, number: "1")

      delete move_box_path(archived, box)

      expect(response).to redirect_to(move_boxes_path(archived))
      expect(box.reload).not_to be_discarded
    end
  end

  describe "PATCH /moves/:move_id/boxes/:id/fragile" do
    it "marks a box fragile and redirects to the box" do
      box = create(:box, :with_room, move:, number: "1", fragile: false)

      patch fragile_move_box_path(move, box), params: { fragile: true }

      expect(response).to redirect_to(move_box_path(move, box))
      expect(box.reload.fragile?).to be(true)
    end

    it "removes the fragile mark" do
      box = create(:box, :with_room, move:, number: "1", fragile: true)

      patch fragile_move_box_path(move, box), params: { fragile: false }

      expect(box.reload.fragile?).to be(false)
    end

    context "when responding as a Turbo Stream (no reload)" do
      it "streams the whole detail with the fragile chip and a toast" do
        box = create(:box, :with_room, move:, number: "1", fragile: false)

        patch fragile_move_box_path(move, box), params: { fragile: true }, as: :turbo_stream

        expect(response.media_type).to eq(Mime[:turbo_stream].to_s)
        expect(response.body)
          .to include(%(action="replace" target="#{Views::Boxes::Show::ID}"))
          .and include(I18n.t("boxes.fragile_badge"))
          .and include(I18n.t("boxes.set_fragile.marked_fragile"))
        expect(box.reload.fragile?).to be(true)
      end
    end

    it "is blocked for a viewer (403, box untouched)" do
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      box = create(:box, :with_room, move:, number: "1", fragile: false)
      stub_current_user(viewer)

      patch fragile_move_box_path(move, box), params: { fragile: true }

      expect(response).to have_http_status(:forbidden)
      expect(box.reload.fragile?).to be(false)
    end

    it "is blocked on an archived move" do
      archived = create(:move, :archived, created_by: user)
      box = create(:box, :with_room, move: archived, number: "1", fragile: false)

      patch fragile_move_box_path(archived, box), params: { fragile: true }

      expect(response).to redirect_to(move_boxes_path(archived))
      expect(box.reload.fragile?).to be(false)
    end
  end

  describe "GET /moves/:move_id/boxes/:id — fragile mark on the header (#610)" do
    it "shows an editor a 'Mark as fragile' toggle when the box isn't fragile" do
      box = create(:box, :with_room, move:, number: "1", fragile: false)

      get move_box_path(move, box)

      aggregate_failures do
        expect(response.body).to include(I18n.t("boxes.actions.mark_fragile"))
        expect(response.body).to include(fragile_move_box_path(move, box))
      end
    end

    it "shows the current 'Fragile' state with a remove-mark action when fragile" do
      box = create(:box, :with_room, move:, number: "1", fragile: true)

      get move_box_path(move, box)

      aggregate_failures do
        expect(response.body).to include(I18n.t("boxes.fragile_badge"))          # visible state
        expect(response.body).to include(I18n.t("boxes.actions.unmark_fragile")) # aria action
        expect(response.body).to include(fragile_move_box_path(move, box))
      end
    end

    it "shows a viewer the read-only badge but no toggle when the box is fragile" do
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)
      box = create(:box, :with_room, move:, number: "1", fragile: true)

      get move_box_path(move, box)

      aggregate_failures do
        expect(response.body).to include(I18n.t("boxes.fragile_badge"))
        expect(response.body).not_to include(fragile_move_box_path(move, box)) # no toggle form
      end
    end

    it "shows a viewer nothing fragile when the box isn't fragile" do
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)
      box = create(:box, :with_room, move:, number: "1", fragile: false)

      get move_box_path(move, box)

      expect(response.body).not_to include(fragile_move_box_path(move, box))
    end

    it "shows no toggle on an archived (read-only) move" do
      archived = create(:move, :archived, created_by: user)
      box = create(:box, :with_room, move: archived, number: "1", fragile: false)

      get move_box_path(archived, box)

      expect(response.body).not_to include(fragile_move_box_path(archived, box))
    end
  end

  describe "PATCH /moves/:move_id/boxes/:id/transition" do
    it "seals a box that has a room" do
      box = create(:box, :with_room, move:, number: "1", status: "packing")

      patch transition_move_box_path(move, box), params: { to: "sealed" }

      expect(response).to redirect_to(move_box_path(move, box))
      expect(box.reload.status).to eq("sealed")
    end

    it "strips a NUL byte from the seal description instead of returning a 500 (#1111)" do
      box = create(:box, :with_room, move:, number: "1", status: "packing")

      patch transition_move_box_path(move, box),
            params: { to: "sealed", box: { description: "Win\u0000ter coats" } }

      expect(response).to redirect_to(move_box_path(move, box))
      expect(box.reload).to have_attributes(status: "sealed", description: "Winter coats")
    end

    it "refuses to seal a box without a room and keeps it packing" do
      box = create(:box, move:, number: "1", status: "packing", room: nil)

      patch transition_move_box_path(move, box), params: { to: "sealed" }

      expect(response).to redirect_to(move_box_path(move, box))
      expect(box.reload.status).to eq("packing")
      follow_redirect!
      expect(response.body).to include(I18n.t("boxes.transition.room_required"))
    end

    context "when responding as a Turbo Stream (no reload)" do
      it "streams the whole detail in its new state with a toast on a plain seal" do
        box = create(:box, :with_room, move:, number: "1", status: "packing") # no items → plain seal

        patch transition_move_box_path(move, box), params: { to: "sealed" }, as: :turbo_stream

        expect(response.media_type).to eq(Mime[:turbo_stream].to_s)
        expect(response.body)
          .to include(%(action="replace" target="#{Views::Boxes::Show::ID}"))
          .and include(I18n.t("boxes.status.sealed"))
          .and include(I18n.t("boxes.actions.unseal")) # the action set now offers Unseal
          .and include(I18n.t("boxes.transition.transitioned", status: I18n.t("boxes.status.sealed")))
        expect(box.reload.status).to eq("sealed")
      end

      it "streams the detail back to packing on an unseal" do
        box = create(:box, :with_room, move:, number: "1", status: "sealed")

        patch transition_move_box_path(move, box), params: { to: "packing" }, as: :turbo_stream

        expect(response.body)
          .to include(%(action="replace" target="#{Views::Boxes::Show::ID}"))
          .and include(I18n.t("boxes.status.packing"))
        expect(box.reload.status).to eq("packing")
      end

      it "refreshes the now-empty inventory when an unpacked transition cascades items out" do
        box = create(:box, :with_room, move:, number: "1", status: "unpacking")
        item = create(:item, move:, box:, name: "Sole sock", presence_state: "in_box")

        patch transition_move_box_path(move, box), params: { to: "unpacked" }, as: :turbo_stream

        expect(box.reload.status).to eq("unpacked")
        expect(item.reload.presence_state).to eq("removed") # cascade_unpacked
        # The streamed detail re-renders the inventory section as empty (the item is
        # no longer in-box) rather than leaving the stale list — the Codex #390 fix.
        expect(response.body)
          .to include(%(action="replace" target="#{Views::Boxes::Show::ID}"))
          .and include(I18n.t("boxes.contents.empty_title"))
      end

      it "streams an alert toast and the unchanged detail when a roomless seal is refused" do
        box = create(:box, move:, number: "1", status: "packing", room: nil)

        patch transition_move_box_path(move, box), params: { to: "sealed" }, as: :turbo_stream

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body)
          .to include(%(target="#{Components::FlashToasts::ID}"))
          .and include(I18n.t("boxes.transition.room_required"))
          .and include(%(action="replace" target="#{Views::Boxes::Show::ID}"))
        expect(box.reload.status).to eq("packing")
      end

      it "re-streams the detail from the DB when the page was stale (#971)" do
        box = create(:box, :with_room, move:, number: "1", status: "sealed")
        # Another member unseals the box after this request loaded it as sealed.
        allow(Boxes::TransitionStatus).to receive(:new).and_wrap_original do |original|
          Box.where(id: box.id).update_all(status: "packing") # rubocop:disable Rails/SkipsModelValidations
          original.call
        end

        patch transition_move_box_path(move, box), params: { to: "in_transit" }, as: :turbo_stream

        expect(response).to have_http_status(:unprocessable_content)
        expect(box.reload.status).to eq("packing")
        expect(response.body)
          .to include(%(target="#{Components::FlashToasts::ID}"))
          .and include(ERB::Util.h(I18n.t("boxes.transition.invalid")))
          .and include(%(action="replace" target="#{Views::Boxes::Show::ID}"))
          .and include(I18n.t("boxes.status.packing"))
          .and include(I18n.t("boxes.actions.seal")) # the packing action set, not sealed's
        expect(response.body).not_to include(I18n.t("boxes.actions.unseal"))
      end

      it "sends the user to the boxes home when the box was deleted meanwhile (#980)" do
        box = create(:box, :with_room, move:, number: "1", status: "packing")
        # Another member deletes the box after this request loaded it.
        allow(Boxes::TransitionStatus).to receive(:new).and_wrap_original do |original|
          Boxes::Delete.new.call(box: Box.find(box.id), actor: user)
          original.call
        end

        patch transition_move_box_path(move, box), params: { to: "sealed" }, as: :turbo_stream

        expect(response).to redirect_to(move_boxes_path(move))
        expect(response).to have_http_status(:see_other)
        expect(flash[:alert]).to eq(I18n.t("boxes.transition.deleted"))
        expect(Box.unscoped.find(box.id).status).to eq("packing")
      end
    end

    it "rejects an illegal transition" do
      box = create(:box, :with_room, move:, number: "1", status: "packing")

      patch transition_move_box_path(move, box), params: { to: "unpacked" }

      expect(box.reload.status).to eq("packing")
    end

    it "is blocked on an archived move" do
      archived = create(:move, :archived, created_by: user)
      box = create(:box, :with_room, move: archived, number: "1", status: "packing")

      patch transition_move_box_path(archived, box), params: { to: "sealed" }

      expect(response).to redirect_to(move_boxes_path(archived))
      expect(box.reload.status).to eq("packing")
    end

    it "persists a description supplied at seal time (one transaction)" do
      box = create(:box, :with_room, move:, number: "1", status: "packing")

      patch transition_move_box_path(move, box),
            params: { to: "sealed", box: { description: "Clothes, Books" } }

      expect(box.reload.status).to eq("sealed")
      expect(box.description).to eq("Clothes, Books")
    end

    it "leaves the description untouched on a non-seal transition" do
      box = create(:box, :with_room, move:, number: "1", status: "sealed", description: "Kept")

      patch transition_move_box_path(move, box), params: { to: "in_transit", box: { description: "x" } }

      expect(box.reload.description).to eq("Kept")
    end
  end

  describe "GET /moves/:move_id/boxes/:id/seal" do
    it "renders the seal-modal frame with an auto-suggested description" do
      box = create(:box, :with_room, move:, number: "1", status: "packing")
      create(:item, move:, box:, name: "Mug")

      get seal_move_box_path(move, box)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("boxes.seal.title"))
      expect(response.body).to include("Mug") # deterministic suggestion (fake provider)
      # Regenerate opts out of Turbo prefetch so a hover can't spend AI quota.
      expect(response.body).to include('data-turbo-prefetch="false"')
    end

    it "is unprocessable for a box that cannot be sealed" do
      box = create(:box, :with_room, move:, number: "1", status: "in_transit")

      get seal_move_box_path(move, box)

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "is unprocessable (no AI spend) for a roomless box — the seal would fail room_required" do
      box = create(:box, move:, number: "1", status: "packing", room: nil)

      get seal_move_box_path(move, box)

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "GET /moves/:move_id/boxes/:id/description_suggestion" do
    it "returns the suggested description as JSON" do
      box = create(:box, :with_room, move:, number: "1", status: "packing")
      create(:item, move:, box:, name: "Novel")

      get description_suggestion_move_box_path(move, box)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["description"]).to eq("Novel")
    end
  end

  describe "without a tenant (apex/public)" do
    it "returns 404 (non-disclosing)" do
      stub_current_tenant(nil)

      get move_boxes_path(move)

      expect(response).to have_http_status(:not_found)
    end
  end

  # D11 — mutation is gated on the editor role via ActionPolicy
  # (MovePolicy#edit_contents?, checked in require_writable_move!).
  describe "role enforcement on mutation" do
    it "forbids a viewer from creating a box (403)" do
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)

      expect do
        post move_boxes_path(move), params: { box: { number: "9" } }
      end.not_to change(move.boxes, :count)

      expect(response).to have_http_status(:forbidden)
    end

    it "lets a contributor create a box" do
      contributor = create(:user)
      create(:move_membership, move:, user: contributor, role: "contributor")
      stub_current_user(contributor)

      expect do
        post move_boxes_path(move), params: { box: { number: "9" } }
      end.to change(move.boxes, :count).by(1)
    end

    # The AI-suggestion endpoints can spend the Move's vendor quota, so a viewer
    # must not be able to trigger them even by hitting the URL directly.
    it "forbids a viewer from the AI suggestion endpoints (403)" do
      box = create(:box, :with_room, move:, number: "1", status: "packing")
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)

      get description_suggestion_move_box_path(move, box)
      expect(response).to have_http_status(:forbidden)

      get seal_move_box_path(move, box)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "in-place unpacking grid (#727)" do
    it "renders chip toggles, the unpack-photo control and the progress header while unpacking" do
      box = create(:box, :with_room, move:, number: "7", status: "unpacking")
      photo = create(:media, move:, box:)
      plates = create(:item, move:, box:, source_media: photo, name: "Plates")
      mugs = create(:item, move:, box:, source_media: photo, name: "Mugs", presence_state: "removed")
      create(:item, :manual, move:, box:, name: "Lamp")

      get move_box_path(move, box)

      aggregate_failures do
        expect(response.body).to include(I18n.t("boxes.contents.unpacked_count", count: 1, total: 3))
        # In-box chip is a mark-unpacked toggle; removed chip is a restore toggle.
        expect(response.body).to include(move_box_unpacking_remove_path(move, box, plates))
        expect(response.body).to include(move_box_unpacking_restore_path(move, box, mugs))
        expect(response.body).to include(%(name="origin" value="box"))
        # The photo still has an in-box item, so the photo-level unpack renders.
        expect(response.body).to include(move_box_unpacking_photo_remove_path(move, box, media_id: photo.id))
        # Standalone card toggle.
        expect(response.body).to include(I18n.t("boxes.contents.mark_unpacked"))
        # The tile alone carries the review link; no form ever nests in an anchor.
        expect(Capybara.string(response.body)).to have_css("a[href*='review']")
        expect(Capybara.string(response.body)).to have_no_css("a form")
        expect(Capybara.string(response.body)).to have_no_css("a a")
      end
    end

    it "hides the unpack-photo control once every item of the photo is removed" do
      box = create(:box, :with_room, move:, number: "7", status: "unpacking")
      photo = create(:media, move:, box:)
      create(:item, move:, box:, source_media: photo, name: "Plates", presence_state: "removed")

      get move_box_path(move, box)

      expect(response.body).not_to include(move_box_unpacking_photo_remove_path(move, box, media_id: photo.id))
      expect(response.body).to include(I18n.t("boxes.gallery.unpacked"))
    end

    it "shows checked states without any toggle forms on an archived move" do
      archived = create(:move, :archived, created_by: user)
      box = create(:box, :with_room, move: archived, number: "7", status: "unpacking")
      photo = create(:media, move: archived, box:)
      create(:item, move: archived, box:, source_media: photo, name: "Plates", presence_state: "removed")
      create(:item, move: archived, box:, source_media: photo, name: "Mugs")

      get move_box_path(archived, box)

      aggregate_failures do
        expect(response.body).to include(I18n.t("boxes.contents.unpacked_count", count: 1, total: 2))
        expect(response.body).not_to include(move_box_unpacking_photo_remove_path(archived, box, media_id: photo.id))
        expect(response.body).not_to include(%(name="origin" value="box"))
        expect(response.body).not_to include(I18n.t("boxes.contents.unpack_photo"))
      end
    end

    it "keeps the packing grid unchanged: no removed items, no toggles, plain count" do
      box = create(:box, :with_room, move:, number: "7", status: "packing")
      photo = create(:media, move:, box:)
      create(:item, move:, box:, source_media: photo, name: "Plates")
      create(:item, move:, box:, source_media: photo, name: "Ghost", presence_state: "removed")

      get move_box_path(move, box)

      aggregate_failures do
        expect(response.body).to include(I18n.t("boxes.contents.count", count: 1))
        expect(response.body).not_to include("Ghost")
        expect(response.body).not_to include(I18n.t("boxes.contents.unpack_photo"))
        expect(response.body).not_to include(%(name="origin" value="box"))
      end
    end
  end

  describe "find-list pin on the box contents grid (#747)" do
    it "renders pin toggles on a sealed box: chips on photo cards, an icon overlay on standalone cards" do
      box = create(:box, :with_room, move:, number: "7", status: "sealed")
      photo = create(:media, move:, box:)
      plates = create(:item, move:, box:, source_media: photo, name: "Plates")
      lamp = create(:item, :manual, move:, box:, name: "Lamp")

      get move_box_path(move, box)

      aggregate_failures do
        expect(response.body).to include(%(id="#{Components::FindLists::Toggle.dom_id(plates, variant: :chip)}"))
        expect(response.body).to include(%(id="#{Components::FindLists::Toggle.dom_id(lamp)}"))
        expect(response.body).to include(move_find_list_pin_path(move, item_id: plates.id))
        expect(response.body).to include(move_find_list_pin_path(move, item_id: lamp.id))
        # The tile alone carries the review link; no form ever nests in an anchor.
        expect(Capybara.string(response.body)).to have_css("a[href*='review']")
        expect(Capybara.string(response.body)).to have_no_css("a form")
        expect(Capybara.string(response.body)).to have_no_css("a a")
      end
    end

    it "renders the pinned state for the current user's existing pins" do
      box = create(:box, :with_room, move:, number: "7", status: "in_transit")
      photo = create(:media, move:, box:)
      plates = create(:item, move:, box:, source_media: photo, name: "Plates")
      create(:find_list_entry, move:, user:, item: plates)

      get move_box_path(move, box)

      # NB: the pin and unpin routes share one URL string (POST vs DELETE), so
      # pinned-vs-not must be asserted on the rendered labels, never the paths.
      aggregate_failures do
        expect(response.body).to include(I18n.t("find_lists.toggle.remove", name: "Plates"))
        expect(response.body).not_to include(I18n.t("find_lists.toggle.add", name: "Plates"))
      end
    end

    it "does not treat another member's pin as pinned" do
      other = create(:user)
      create(:move_membership, move:, user: other, role: "contributor")
      box = create(:box, :with_room, move:, number: "7", status: "sealed")
      plates = create(:item, move:, box:, source_media: create(:media, move:, box:), name: "Plates")
      create(:find_list_entry, move:, user: other, item: plates)

      get move_box_path(move, box)

      aggregate_failures do
        expect(response.body).to include(I18n.t("find_lists.toggle.add", name: "Plates"))
        expect(response.body).not_to include(I18n.t("find_lists.toggle.remove", name: "Plates"))
      end
    end

    it "renders no pin toggles while packing or unpacking (unpack toggles own that surface)" do
      packing = create(:box, :with_room, move:, number: "7", status: "packing")
      create(:item, move:, box: packing, source_media: create(:media, move:, box: packing), name: "Plates")

      get move_box_path(move, packing)
      expect(response.body).not_to include("find-list-toggle")

      unpacking = create(:box, :with_room, move:, number: "8", status: "unpacking")
      mugs = create(:item, move:, box: unpacking, source_media: create(:media, move:, box: unpacking), name: "Mugs")

      get move_box_path(move, unpacking)

      aggregate_failures do
        expect(response.body).to include(move_box_unpacking_remove_path(move, unpacking, mugs))
        expect(response.body).not_to include("find-list-toggle")
      end
    end

    it "renders working pin toggles for a viewer (personal rows need no editable move)" do
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)
      box = create(:box, :with_room, move:, number: "7", status: "sealed")
      plates = create(:item, move:, box:, source_media: create(:media, move:, box:), name: "Plates")

      get move_box_path(move, box)

      expect(response.body).to include(move_find_list_pin_path(move, item_id: plates.id))
    end
  end
end
