# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Items" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }
  let(:box) { create(:box, move:) }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  describe "GET /moves/:move_id/boxes/:box_id/items/new" do
    it "renders the manual add form" do
      get new_move_box_item_path(move, box)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("items.new.title"))
      expect(response.body).to include(I18n.t("items.form.name"))
    end

    it "redirects a pure add-form on a non-packing box back to the box" do
      sealed = create(:box, move:, status: "sealed")

      get new_move_box_item_path(move, sealed)

      expect(response).to redirect_to(move_box_path(move, sealed))
      expect(flash[:alert]).to eq(I18n.t("items.create.box_closed"))
    end
  end

  describe "POST /moves/:move_id/boxes/:box_id/items" do
    it "creates a confirmed manual item and redirects to the box" do
      expect do
        post move_box_items_path(move, box), params: { item: { name: "Lamp" } }
      end.to change(box.items, :count).by(1)

      item = box.items.last
      expect(item).to have_attributes(name: "Lamp", created_via: "manual", review_state: "confirmed")
      expect(response).to redirect_to(move_box_path(move, box))
    end

    it "strips a NUL byte from the name instead of returning a 500 (#1105)" do
      expect do
        post move_box_items_path(move, box), params: { item: { name: "La\u0000mp" } }
      end.to change(box.items, :count).by(1)

      expect(box.items.last.name).to eq("Lamp")
      expect(response).to redirect_to(move_box_path(move, box))
    end

    it "re-renders with errors for a blank name" do
      post move_box_items_path(move, box), params: { item: { name: "" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t("items.new.title"))
    end

    it "refuses a pure add to a non-packing box (defence in depth behind the hidden link)" do
      sealed = create(:box, move:, status: "sealed")

      expect do
        post move_box_items_path(move, sealed), params: { item: { name: "Lamp" } }
      end.not_to change(sealed.items, :count)

      expect(response).to redirect_to(move_box_path(move, sealed))
      expect(flash[:alert]).to eq(I18n.t("items.create.box_closed"))
    end

    it "still allows a recovery add (settled-orphan source photo) on a non-packing box" do
      sealed = create(:box, move:, status: "sealed")
      media = create(:media, move:, box: sealed) # orphan: no items, no suggestions, no in-flight run

      expect do
        post move_box_items_path(move, sealed),
             params: { item: { name: "Missed mug", source_media_id: media.id } }
      end.to change(sealed.items, :count).by(1)
    end

    it "refuses a recovery add on an unpacked (terminal) box (#855)" do
      unpacked = create(:box, :with_room, move:, status: "unpacked")
      media = create(:media, move:, box: unpacked)

      expect do
        post move_box_items_path(move, unpacked),
             params: { item: { name: "Missed mug", source_media_id: media.id } }
      end.not_to change(unpacked.items, :count)

      expect(response).to redirect_to(move_box_path(move, unpacked))
      expect(flash[:alert]).to eq(I18n.t("items.create.box_closed"))
    end

    it "still gates a forged/stale source_media_id that doesn't resolve (no bypass)" do
      sealed = create(:box, move:, status: "sealed")

      expect do
        post move_box_items_path(move, sealed),
             params: { item: { name: "Sneaky", source_media_id: SecureRandom.uuid } }
      end.not_to change(sealed.items, :count)

      expect(response).to redirect_to(move_box_path(move, sealed))
      expect(flash[:alert]).to eq(I18n.t("items.create.box_closed"))
    end
  end

  describe "GET /moves/:move_id/items/:id" do
    it "renders the detail/edit screen" do
      item = create(:item, :manual, move:, box:, name: "Toaster")

      get move_item_path(move, item)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("items.show.title")).and include("Toaster")
    end

    it "offers a seeded similar-items search in editable and read-only modes (#724)" do
      item = create(:item, :manual, move:, box:, name: "Extension lead")
      similar_href = move_search_path(move, q: "Extension lead")

      get move_item_path(move, item)
      expect(response.body).to include(I18n.t("items.show.search_similar")).and include(similar_href)

      archived_move = create(:move, :archived, created_by: user)
      archived_box = create(:box, move: archived_move, number: "9")
      archived_item = create(:item, :manual, move: archived_move, box: archived_box, name: "Extension lead")

      get move_item_path(archived_move, archived_item)
      expect(response.body).to include(I18n.t("items.show.search_similar"))
        .and include(move_search_path(archived_move, q: "Extension lead"))
    end

    it "notes the other in-box items detected in the same photo" do
      media = create(:media, move:, box:)
      item = create(:item, move:, box:, name: "Coffee machine", source_media: media)
      create(:item, move:, box:, name: "Kettle", source_media: media)

      get move_item_path(move, item)

      expect(response.body).to include(I18n.t("items.show.from_same_photo", count: 1))
    end

    it "omits the photo-siblings note for a manually-added item" do
      item = create(:item, :manual, move:, box:, name: "Lamp")

      get move_item_path(move, item)

      expect(response.body).not_to include("in this photo")
    end

    it "shows the same-group rail with the family's other members and their boxes (#642)" do
      office = create(:box, move:, number: "7", room: create(:room, move:, name: "Office"))
      item = create(:item, :auto_confirmed, move:, box:, name: "AA battery")
      create(:item, :auto_confirmed, move:, box: office, name: "AAA battery")
      Clusters::Recompute.new.call(move:)

      get move_item_path(move, item)

      expect(response.body).to include(I18n.t("items.show.same_group"))
      expect(response.body).to include("AAA battery") # the sibling
      expect(response.body).to include("Box #007").and include("Office") # its locator
      expect(response.body).to include(move_gallery_group_path(move, move.item_clusters.sole))
      expect(response.body).to include(move_item_path(move, move.items.find_by(name: "AAA battery")))
    end

    it "omits the same-group rail when the item is in no cluster" do
      item = create(:item, :auto_confirmed, move:, box:, name: "Unique heirloom clock")
      Clusters::Recompute.new.call(move:)

      get move_item_path(move, item)

      expect(response.body).not_to include(I18n.t("items.show.same_group"))
    end
  end

  describe "phase-aware remove control (C3)" do
    it "renders Delete while the box is still packing" do
      item = create(:item, :manual, move:, box: create(:box, move:, status: "packing"))

      get move_item_path(move, item)

      expect(response.body).to include(I18n.t("items.show.delete"))
      expect(response.body).not_to include(I18n.t("items.show.mark_unpacked"))
    end

    it "renders Mark unpacked once the box is unpacking" do
      item = create(:item, :manual, move:, box: create(:box, move:, status: "unpacking"))

      get move_item_path(move, item)

      expect(response.body).to include(I18n.t("items.show.mark_unpacked"))
      expect(response.body).not_to include(I18n.t("items.show.delete"))
    end

    it "always offers Restore (not Delete) for an already-removed item, even while packing" do
      item = create(:item, :manual, move:, box: create(:box, move:, status: "packing"),
                                    presence_state: "removed")

      get move_item_path(move, item)

      expect(response.body).to include(I18n.t("items.show.restore"))
      expect(response.body).not_to include(I18n.t("items.show.delete"))
    end

    it "renders no removal control on a closed (sealed / in_transit) box (#290)" do
      %w[sealed in_transit].each do |phase|
        item = create(:item, :manual, move:, box: create(:box, move:, status: phase))

        get move_item_path(move, item)

        aggregate_failures do
          expect(response.body).not_to include(I18n.t("items.show.delete"))
          expect(response.body).not_to include(I18n.t("items.show.mark_unpacked"))
        end
      end
    end
  end

  describe "DELETE /moves/:move_id/items/:id" do
    it "soft-deletes the item and its orphaned photo, redirecting to the box" do
      packing = create(:box, move:, status: "packing")
      media = create(:media, move:, box: packing)
      item = create(:item, move:, box: packing, source_media: media)

      delete move_item_path(move, item)

      aggregate_failures do
        expect(response).to redirect_to(move_box_path(move, packing))
        expect(Item.exists?(item.id)).to be(false)
        expect(Media.exists?(media.id)).to be(false)
        expect(Item.with_discarded.find(item.id)).to be_discarded
      end
    end

    it "keeps a photo shared with another kept item" do
      packing = create(:box, move:, status: "packing")
      media = create(:media, move:, box: packing)
      item = create(:item, move:, box: packing, source_media: media)
      create(:item, move:, box: packing, source_media: media)

      delete move_item_path(move, item)

      expect(Media.exists?(media.id)).to be(true)
    end

    it "refuses to delete on a non-packing box (sealed), redirecting with an alert" do
      item = create(:item, :manual, move:, box: create(:box, move:, status: "sealed"))

      delete move_item_path(move, item)

      aggregate_failures do
        expect(Item.exists?(item.id)).to be(true)
        expect(response).to redirect_to(move_item_path(move, item))
        expect(flash[:alert]).to eq(I18n.t("items.destroy.wrong_phase"))
      end
    end
  end

  describe "PATCH /moves/:move_id/items/:id" do
    it "updates editable attributes" do
      item = create(:item, :manual, move:, box:, name: "Old")

      patch move_item_path(move, item), params: { item: { name: "New" } }

      expect(item.reload).to have_attributes(name: "New")
      expect(response).to redirect_to(move_item_path(move, item))
    end

    it "strips a NUL byte from the edited name instead of returning a 500 (#1105)" do
      item = create(:item, :manual, move:, box:, name: "Old")

      patch move_item_path(move, item), params: { item: { name: "Ne\u0000w" } }

      expect(item.reload).to have_attributes(name: "New")
      expect(response).to redirect_to(move_item_path(move, item))
    end

    it "re-renders the editable form (not the read-only view) on a validation error" do
      item = create(:item, :manual, move:, box:, name: "Old")

      patch move_item_path(move, item), params: { item: { name: "" } }

      expect(response).to have_http_status(:unprocessable_content)
      # The editor must keep the (auto-saving) form to fix the error, not fall into
      # read-only — the inline save-status badge marks the editable surface.
      expect(response.body).to include(Components::Ui::SaveStatus::ID)
      expect(response.body).not_to include(I18n.t("items.show.view_only"))
    end

    it "keeps the original state chip (not Confirmed) when a rejected edit re-renders" do
      item = create(:item, :auto_confirmed, move:, box:, name: "Old")

      patch move_item_path(move, item), params: { item: { name: "" } }

      expect(response).to have_http_status(:unprocessable_content)
      # The save failed, so the overlaid chip must still read its persisted state,
      # not the unsaved in-memory promotion to confirmed.
      expect(response.body).to include(I18n.t("items.state.auto_confirmed"))
      expect(response.body).not_to include(I18n.t("items.state.confirmed"))
      expect(item.reload.review_state).to eq("auto_confirmed")
    end
  end

  describe "Confirm item (#375)" do
    let(:confirm) { I18n.t("items.show.confirm") }

    it "offers Confirm on a pending item and confirms it as is" do
      item = create(:item, move:, box:, name: "Cable", review_state: "needs_correction")

      get move_item_path(move, item)
      expect(response.body).to include(confirm)

      patch move_item_path(move, item), params: { item: { name: "Cable" } }

      expect(item.reload).to have_attributes(name: "Cable", review_state: "confirmed")
      follow_redirect!
      expect(response.body).not_to include(confirm)
    end

    it "submits the autosave form itself, so a renamed item is confirmed under its new name" do
      item = create(:item, move:, box:, name: "Cable", review_state: "pending_review")

      get move_item_path(move, item)
      form_id = Components::ItemForm::AUTOSAVE_ID
      expect(response.body).to include(%(id="#{form_id}"))
      expect(response.body).to match(/<button[^>]*id="#{Views::Items::Show::CONFIRM_ID}"[^>]*form="#{form_id}"/)

      # The autosaved rename confirms and its stream drops the Confirm button.
      patch move_item_path(move, item), params: { item: { name: "HDMI cable" } }, as: :turbo_stream
      expect(response.body).to include(%(action="remove" target="#{Views::Items::Show::CONFIRM_ID}"))
      expect(item.reload).to have_attributes(name: "HDMI cable", review_state: "confirmed")
    end

    it "does not offer Confirm on a reviewed or unpacked item" do
      reviewed = create(:item, move:, box:, review_state: "confirmed")
      removed = create(:item, move:, box:, review_state: "pending_review", presence_state: "removed")

      [reviewed, removed].each do |item|
        get move_item_path(move, item)
        expect(response.body).not_to include(confirm)
      end
    end
  end

  describe "PATCH /moves/:move_id/items/:id (Turbo auto-save)" do
    it "swaps the save-status badge with a Saved confirmation" do
      item = create(:item, :manual, move:, box:, name: "Old")

      patch move_item_path(move, item), params: { item: { name: "New" } }, as: :turbo_stream

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq(Mime[:turbo_stream].to_s)
      expect(response.body).to include("turbo-stream").and include(Components::Ui::SaveStatus::ID)
      expect(response.body).to include(I18n.t("items.show.saved"))
      expect(item.reload).to have_attributes(name: "New")
    end

    it "refreshes the state chip to Confirmed when an auto_confirmed item is edited" do
      item = create(:item, :auto_confirmed, move:, box:, name: "Old")

      patch move_item_path(move, item), params: { item: { name: "New" } }, as: :turbo_stream

      expect(response).to have_http_status(:ok)
      # The overlaid review-state chip is streamed alongside the save status so the
      # promotion to confirmed shows without a reload.
      expect(response.body).to include(Components::ItemStateBadge.dom_id(item))
      expect(response.body).to include(I18n.t("items.state.confirmed"))
      expect(item.reload.review_state).to eq("confirmed")
    end

    it "returns an error badge stream (422) on a validation failure" do
      item = create(:item, :manual, move:, box:, name: "Old")

      patch move_item_path(move, item), params: { item: { name: "" } }, as: :turbo_stream

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(Components::Ui::SaveStatus::ID).and include("text-error")
      expect(item.reload.name).to eq("Old")
    end
  end

  describe "GET item page Move picker (#839)" do
    it "lists an unpacked box disabled, after the boxes it can move to" do
      open = create(:box, move:, number: "8")
      unpacked = create(:box, move:, status: "unpacked", number: "9")
      item = create(:item, :manual, move:, box:)

      get move_item_path(move, item)

      page = response.parsed_body
      options = page.css("select[name=target_box_id] option")
      aggregate_failures do
        expect(options.pluck("value")).to eq([open.id, unpacked.id])
        expect(options.first["disabled"]).to be_nil
        expect(options.last["disabled"]).not_to be_nil
        expect(options.last.text).to include("(unpacked)")
      end
    end

    it "hides the Move control when every other box is unpacked" do
      create(:box, move:, status: "unpacked", number: "9")
      item = create(:item, :manual, move:, box:)

      get move_item_path(move, item)

      expect(response.body).not_to include('name="target_box_id"')
    end

    # #1076: boxes "1" and "01" both pad to "001" — the options must stay
    # distinguishable (open and disabled unpacked alike).
    it "keeps boxes numbered \"1\" and \"01\" distinguishable" do
      one = create(:box, move:, number: "1")
      zero_one = create(:box, move:, number: "01")
      unpacked_one = create(:box, move:, status: "unpacked", number: "2")
      unpacked_zero_two = create(:box, move:, status: "unpacked", number: "02")
      item = create(:item, :manual, move:, box:)

      get move_item_path(move, item)

      options = response.parsed_body.css("select[name=target_box_id] option")
      labels = options.to_h { |o| [o["value"], o.text.strip] }
      aggregate_failures do
        expect(labels.values.uniq.size).to eq(labels.size)
        expect(labels[one.id]).not_to eq(labels[zero_one.id])
        expect(labels[unpacked_one.id]).not_to eq(labels[unpacked_zero_two.id])
      end
    end
  end

  describe "PATCH /moves/:move_id/items/:id/move" do
    it "moves the item to the target box, keeping presence in_box" do
      target = create(:box, move:)
      item = create(:item, :manual, move:, box:)

      patch move_move_item_path(move, item), params: { target_box_id: target.id }

      expect(item.reload.box).to eq(target)
      expect(item.presence_state).to eq("in_box")
    end

    it "completes an emptied unpacking source box with a linking toast (#757)" do
      source = create(:box, move:, status: "unpacking", number: "3")
      target = create(:box, move:, status: "unpacking", number: "8")
      item = create(:item, :manual, move:, box: source)

      patch move_move_item_path(move, item), params: { target_box_id: target.id }
      follow_redirect!

      aggregate_failures do
        expect(source.reload.status).to eq("unpacked")
        expect(target.reload.status).to eq("unpacking")
        expect(response.body)
          .to include(I18n.t("items.move.moved_box_unpacked", number: "008", source: "003"))
          .and include(I18n.t("items.move.view_box"))
          .and include(move_box_path(move, source))
      end
    end

    it "links the box the action actually left, not the pre-call box (#757 Codex R2)" do
      stale = create(:box, move:, status: "unpacking", number: "3")
      left = create(:box, move:, status: "unpacked", number: "4") # re-boxed + completed under the lock
      target = create(:box, move:, number: "8")
      item = create(:item, :manual, move:, box: stale)
      raced = instance_double(Items::Move)
      allow(Items::Move).to receive(:new).and_return(raced)
      allow(raced).to receive(:call) do
        item.update!(box: target)
        Dry::Monads::Success(item: item, source_box: left, source_completed: true)
      end

      patch move_move_item_path(move, item), params: { target_box_id: target.id }
      follow_redirect!

      expect(response.body)
        .to include(I18n.t("items.move.moved_box_unpacked", number: "008", source: "004"))
        .and include(move_box_path(move, left))
    end

    it "keeps the plain moved toast when the source box isn't completed" do
      source = create(:box, move:, status: "unpacking", number: "3")
      target = create(:box, move:, number: "8")
      item = create(:item, :manual, move:, box: source)
      create(:item, :manual, move:, box: source)

      patch move_move_item_path(move, item), params: { target_box_id: target.id }
      follow_redirect!

      aggregate_failures do
        expect(source.reload.status).to eq("unpacking")
        expect(response.body).to include(I18n.t("items.move.moved", number: "008"))
        expect(response.body).not_to include(I18n.t("items.move.view_box"))
      end
    end

    it "refuses an unpacked destination with a toast and leaves the item in place (#839)" do
      source = create(:box, move:, status: "unpacking", number: "3")
      target = create(:box, move:, status: "unpacked", number: "8")
      item = create(:item, :manual, move:, box: source)

      patch move_move_item_path(move, item), params: { target_box_id: target.id }

      aggregate_failures do
        expect(response).to redirect_to(move_item_path(move, item))
        expect(flash[:alert]).to eq(I18n.t("items.move.box_unpacked", number: "008"))
        expect(item.reload.box).to eq(source)
        expect(item.presence_state).to eq("in_box")
        expect(source.reload.status).to eq("unpacking") # the refusal completes nothing
      end
      follow_redirect!
      expect(response.body).to include(I18n.t("items.move.box_unpacked", number: "008"))
    end

    it "does not claim a completion when the emptied source box is still packing" do
      source = create(:box, move:, status: "packing", number: "3")
      target = create(:box, move:, number: "8")
      item = create(:item, :manual, move:, box: source)

      patch move_move_item_path(move, item), params: { target_box_id: target.id }
      follow_redirect!

      aggregate_failures do
        expect(source.reload.status).to eq("packing")
        expect(response.body).to include(I18n.t("items.move.moved", number: "008"))
      end
    end
  end

  describe "PATCH mark_removed / restore" do
    it "toggles presence without changing review state (unpacking box)" do
      box = create(:box, move:, status: "unpacking")
      item = create(:item, :manual, move:, box:)
      create(:item, :manual, move:, box:) # more remain — no auto-complete (#755)

      patch mark_removed_move_item_path(move, item)
      expect(item.reload.presence_state).to eq("removed")
      expect(item.review_state).to eq("confirmed")

      patch restore_move_item_path(move, item)
      expect(item.reload.presence_state).to eq("in_box")
    end

    it "refuses mark_removed while the box is still packing (delete is the tool)" do
      item = create(:item, :manual, move:, box: create(:box, move:, status: "packing"))

      patch mark_removed_move_item_path(move, item)

      aggregate_failures do
        expect(item.reload.presence_state).to eq("in_box")
        expect(flash[:alert]).to eq(I18n.t("items.mark_removed.wrong_phase"))
      end
    end
  end

  describe "PATCH mark_removed / restore as Turbo Stream (no reload)" do
    it "streams the badges + footer controls when marking an item removed" do
      box = create(:box, move:, status: "unpacking")
      item = create(:item, :manual, move:, box:)
      create(:item, :manual, move:, box:) # more remain — no auto-complete (#755)

      patch mark_removed_move_item_path(move, item), as: :turbo_stream

      expect(response.media_type).to eq(Mime[:turbo_stream].to_s)
      expect(response.body)
        .to include(%(action="replace" target="#{Components::Items::StateBadges::ID}"))
        .and include(%(action="replace" target="#{Components::Items::PresenceControls::ID}"))
        .and include(I18n.t("items.presence.removed"))   # the "Removed" chip appears
        .and include(I18n.t("items.show.restore"))       # the footer now offers Restore
        .and include(I18n.t("items.mark_removed.removed"))
      expect(item.reload.presence_state).to eq("removed")
    end

    it "streams the badges + footer controls back when restoring an item" do
      item = create(:item, :manual, move:, box: create(:box, move:, status: "unpacking"),
                                    presence_state: "removed")

      patch restore_move_item_path(move, item), as: :turbo_stream

      expect(response.body)
        .to include(%(action="replace" target="#{Components::Items::StateBadges::ID}"))
        .and include(%(action="replace" target="#{Components::Items::PresenceControls::ID}"))
        .and include(I18n.t("items.show.mark_unpacked")) # in-box on an unpacking box
        .and include(I18n.t("items.restore.restored"))
      expect(item.reload.presence_state).to eq("in_box")
    end

    it "refreshes the same-group rail so it follows presence (#643)" do
      # A grouped item unpacked mid-session must not keep claiming it's "in the
      # same group" — the presence stream replaces the rail target, and its
      # content vanishes because the item is no longer searchable.
      box = create(:box, move:, status: "unpacking", number: "2")
      other = create(:box, move:, number: "7")
      item = create(:item, :auto_confirmed, move:, box:, name: "AA battery")
      create(:item, :auto_confirmed, move:, box: other, name: "AAA battery")
      Clusters::Recompute.new.call(move:)

      patch mark_removed_move_item_path(move, item), as: :turbo_stream

      expect(response.body).to include(%(action="replace" target="#{Components::Items::GroupRail::ID}"))
      expect(response.body).not_to include(I18n.t("items.show.same_group")) # rail emptied
    end

    it "swaps the toast to a linking box-unpacked toast when the last item completes the box (#755)" do
      box = create(:box, move:, status: "unpacking", number: "7")
      item = create(:item, :manual, move:, box:)

      patch mark_removed_move_item_path(move, item), as: :turbo_stream

      aggregate_failures do
        expect(box.reload.status).to eq("unpacked")
        expect(response.body)
          .to include(%(action="replace" target="#{Components::Items::StateBadges::ID}"))
          .and include(I18n.t("items.mark_removed.box_unpacked", number: "007"))
          .and include(I18n.t("items.mark_removed.view_box"))
          .and include(move_box_path(move, box))
        expect(response.body).not_to include(I18n.t("items.mark_removed.removed"))
      end
    end

    it "offers the reopen link (not a dead Restore) after the completing removal, and refuses a stale restore (#756)" do
      box = create(:box, move:, status: "unpacking", number: "7")
      item = create(:item, :manual, move:, box:)

      patch mark_removed_move_item_path(move, item), as: :turbo_stream

      aggregate_failures do
        # The very response that completed the box must not render a Restore
        # that would contradict it — it renders the reopen link instead.
        expect(response.body).to include(I18n.t("items.show.reopen_to_restore"))
          .and include(move_box_unpacking_path(move, box))
        expect(response.body).not_to include(I18n.t("items.show.restore"))
      end

      # A stale/direct restore on the completed box is refused, nothing mutates.
      patch restore_move_item_path(move, item), as: :turbo_stream

      aggregate_failures do
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(I18n.t("items.restore.box_unpacked"))
        expect(item.reload.presence_state).to eq("removed")
        expect(box.reload.status).to eq("unpacked")
      end
    end

    it "derives the toast from the box's reality when this request lost the completion race (#756 R7)" do
      box = create(:box, move:, status: "unpacking", number: "7")
      item = create(:item, :manual, move:, box:)
      raced = instance_double(Items::Unpack)
      allow(Items::Unpack).to receive(:new).and_return(raced)
      allow(raced).to receive(:call) do
        item.update!(presence_state: "removed")
        box.update!(status: "unpacked") # the concurrent winner completed the box
        Dry::Monads::Success(item: item, completed_box: nil)
      end

      patch mark_removed_move_item_path(move, item), as: :turbo_stream

      expect(response.body).to include(I18n.t("items.mark_removed.box_unpacked", number: "007"))
      expect(response.body).not_to include(I18n.t("items.mark_removed.removed"))
    end

    it "carries the box-unpacked linking toast across the no-JS redirect (#755)" do
      box = create(:box, move:, status: "unpacking", number: "7")
      item = create(:item, :manual, move:, box:)

      patch mark_removed_move_item_path(move, item)
      follow_redirect!

      expect(response.body)
        .to include(I18n.t("items.mark_removed.box_unpacked", number: "007"))
        .and include(I18n.t("items.mark_removed.view_box"))
    end

    it "streams an alert toast (no DOM change) when mark_removed hits the wrong phase" do
      item = create(:item, :manual, move:, box: create(:box, move:, status: "packing"))

      patch mark_removed_move_item_path(move, item), as: :turbo_stream

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body)
        .to include(%(target="#{Components::FlashToasts::ID}"))
        .and include(I18n.t("items.mark_removed.wrong_phase"))
      expect(response.body).not_to include(%(target="#{Components::Items::PresenceControls::ID}"))
    end
  end

  describe "archived Move (viewer cannot mutate)" do
    let(:move) { create(:move, :archived, created_by: user) }

    it "redirects a create attempt away with the archived notice" do
      expect do
        post move_box_items_path(move, box), params: { item: { name: "Nope" } }
      end.not_to change(Item, :count)

      expect(response).to redirect_to(move_boxes_path(move))
      # The full archived alert (not the short moves.read_only status label —
      # the two keys must not collide in YAML).
      expect(flash[:alert]).to eq(I18n.t("moves.archived_alert"))
    end
  end

  describe "POST /moves/:move_id/items/:id/generate_image (#416)" do
    let(:move) { create(:move, created_by: user, image_provider: "fake") } # fake = image-ready, no key
    let(:item) { create(:item, :manual, move:, box:, name: "Brass lamp") }

    it "enqueues the generation job and streams the item card into a generating state" do
      allow(Items::GenerateImageJob).to receive(:perform_later)

      post generate_image_move_item_path(move, item), as: :turbo_stream

      aggregate_failures do
        expect(Items::GenerateImageJob).to have_received(:perform_later)
          .with(item.id, hash_including(tenant: Apartment::Tenant.current))
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(Components::Boxes::ItemCard.dom_id(item))
        expect(response.body).to include(I18n.t("boxes.contents.generating"))
      end
    end

    it "reflects the completed card, not a stale spinner, when the job finishes inline (#416)" do
      # The :inline adapter runs the job during the request, so it attaches the
      # image before the response renders; the response must show the image card,
      # not a generating spinner that no later broadcast would clear.
      post generate_image_move_item_path(move, item), as: :turbo_stream

      expect(item.reload.source_media&.image).to be_attached
      expect(response.body).not_to include(I18n.t("boxes.contents.generating"))
    end

    it "shows the retryable placeholder (not a stale spinner) when the job fails inline (#416)" do
      boom = instance_double(ImageProviders::Fake)
      allow(boom).to receive(:generate).and_raise(ProviderHttp::Error, "boom")
      allow(ImageProviders).to receive(:for_move).and_return(boom)

      post generate_image_move_item_path(move, item), as: :turbo_stream

      # Inline failure released the claim, so the card reflects a retryable state:
      # the generate button is present (a stuck spinner card would have none).
      aggregate_failures do
        expect(item.reload.image_generating_at).to be_nil
        expect(response.body).to include(I18n.t("boxes.contents.generate")) # retry button = not a spinner
      end
    end

    it "does not enqueue a second paid job while one is already claimed" do
      item.update!(image_generating_at: Time.current) # a generation is already in flight
      allow(Items::GenerateImageJob).to receive(:perform_later)

      post generate_image_move_item_path(move, item), as: :turbo_stream

      aggregate_failures do
        expect(Items::GenerateImageJob).not_to have_received(:perform_later)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t("boxes.contents.generating")) # still in flight
      end
    end

    it "is rejected (422) when the item already has a photo" do
      item.update!(source_media: create(:media, move:, box:))
      allow(Items::GenerateImageJob).to receive(:perform_later)

      post generate_image_move_item_path(move, item), as: :turbo_stream

      expect(response).to have_http_status(:unprocessable_content)
      expect(Items::GenerateImageJob).not_to have_received(:perform_later)
    end

    it "is rejected (422) when the Move can't generate (no image key)" do
      move.update!(image_provider: "openai", openai_api_key: nil)

      post generate_image_move_item_path(move, item), as: :turbo_stream

      expect(response).to have_http_status(:unprocessable_content)
    end
  end
end
