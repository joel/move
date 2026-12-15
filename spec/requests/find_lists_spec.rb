# frozen_string_literal: true

require "rails_helper"

RSpec.describe "FindLists" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  describe "GET /moves/:move_id/find_list" do
    it "groups entries by box in numeric order with linked headers and struck found items" do
      room = create(:room, move:, name: "Bedroom")
      late_box = create(:box, move:, number: "11")
      early_box = create(:box, move:, number: "7", room:)
      create(:find_list_entry, move:, user:, item: create(:item, move:, box: late_box, name: "Lamp"))
      create(:find_list_entry, move:, user:,
                               item: create(:item, move:, box: early_box, name: "Charger",
                                                   presence_state: "removed"))

      get move_find_list_path(move)

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t("find_lists.show.title"))
        expect(response.body).to include("#{I18n.t("find_lists.show.box_label", number: "007")} · Bedroom")
        expect(response.body).to include(move_box_path(move, early_box)).and include(move_box_path(move, late_box))
        expect(response.body.index("Box 007")).to be < response.body.index("Box 011")
        expect(response.body).to include("line-through").and include(I18n.t("find_lists.show.found"))
        expect(response.body).to include(I18n.t("find_lists.show.found_count", found: 1, total: 2))
        expect(response.body).to include(move_find_list_clear_found_path(move))
      end
    end

    describe "sort (#849)" do
      before do
        create(:find_list_entry, move:, user:, created_at: 2.days.ago,
                                 item: create(:item, move:, box: create(:box, move:, number: "3"), name: "Older"))
        create(:find_list_entry, move:, user:, created_at: 1.day.ago,
                                 item: create(:item, move:, box: create(:box, move:, number: "9"), name: "Newer"))
      end

      # The list holds one select, so the one selected option is the active sort.
      def selected_sort = response.body[/<option value="(\w+)" selected>/, 1]

      it "shows the active order, defaulting to box order" do
        get move_find_list_path(move)

        expect(selected_sort).to eq("box")
        expect(response.body).to include(I18n.t("find_lists.show.sort.room"), I18n.t("find_lists.show.sort.recent"))
        expect(response.body.index("Older")).to be < response.body.index("Newer")
      end

      it "orders by the chosen sort and remembers it on the next visit" do
        get move_find_list_path(move, sort: "recent")
        expect(response.body.index("Newer")).to be < response.body.index("Older")

        get move_find_list_path(move)

        expect(selected_sort).to eq("recent")
        expect(response.body.index("Newer")).to be < response.body.index("Older")
      end

      it "keeps the remembered order when a stream re-renders the list" do
        get move_find_list_path(move, sort: "recent")
        older = move.items.find_by!(name: "Older")

        delete move_find_list_unpin_path(move, older), as: :turbo_stream

        expect(response.body).to include(%(id="#{Components::FindLists::List::SORT_ID}"))
        expect(selected_sort).to eq("recent")
      end

      it "ignores an unknown sort and keeps the remembered one" do
        get move_find_list_path(move, sort: "room")
        get move_find_list_path(move, sort: "bogus")

        expect(selected_sort).to eq("room")
      end
    end

    it "omits the clear button when nothing is found and shows the empty state with no entries" do
      box = create(:box, move:)
      create(:find_list_entry, move:, user:, item: create(:item, move:, box:, name: "Lamp"))

      get move_find_list_path(move)
      expect(response.body).not_to include(move_find_list_clear_found_path(move))

      FindListEntry.delete_all
      get move_find_list_path(move)
      expect(response.body).to include(I18n.t("find_lists.show.empty.title"))
        .and include(move_search_path(move))
    end

    # Row-control rendering is asserted here rather than in an isolated
    # component spec — the repo convention for button_to-bearing components.
    it "offers the swipe and inline found controls to an editor" do
      box = create(:box, move:)
      item = create(:item, move:, box:, name: "Lamp")
      create(:find_list_entry, move:, user:, item:)

      get move_find_list_path(move)

      aggregate_failures do
        expect(response.body).to include("swipe-actions")
        expect(response.body).to include(move_find_list_mark_found_path(move, item_id: item.id))
        expect(response.body).to include("find-list-swipe-found-#{item.id}")
          .and include("find-list-row-found-#{item.id}")
        expect(response.body).to include("find-list-swipe-unpin-#{item.id}")
          .and include("find-list-row-unpin-#{item.id}")
      end
    end

    it "flips the found control to restore on a struck row" do
      box = create(:box, move:)
      item = create(:item, move:, box:, name: "Lamp", presence_state: "removed")
      create(:find_list_entry, move:, user:, item:)

      get move_find_list_path(move)

      expect(response.body).to include(move_find_list_restore_path(move, item_id: item.id))
      expect(response.body).not_to include(move_find_list_mark_found_path(move, item_id: item.id))
    end

    it "offers only unpin on a found row whose box is already unpacked" do
      box = create(:box, move:, status: "unpacked")
      item = create(:item, move:, box:, name: "Lamp", presence_state: "removed")
      create(:find_list_entry, move:, user:, item:)

      get move_find_list_path(move)

      aggregate_failures do
        expect(response.body).not_to include(move_find_list_restore_path(move, item_id: item.id))
        expect(response.body).to include(move_find_list_unpin_path(move, item_id: item.id))
      end
    end

    it "hides the found controls from a viewer but keeps unpin (personal row)" do
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)
      box = create(:box, move:)
      item = create(:item, move:, box:, name: "Lamp")
      create(:find_list_entry, move:, user: viewer, item:)

      get move_find_list_path(move)

      aggregate_failures do
        expect(response.body).not_to include(move_find_list_mark_found_path(move, item_id: item.id))
        expect(response.body).to include(move_find_list_unpin_path(move, item_id: item.id))
      end
    end

    it "never shows another user's entries" do
      other = create(:user)
      box = create(:box, move:)
      create(:find_list_entry, move:, user: other, item: create(:item, move:, box:, name: "Secret Lamp"))

      get move_find_list_path(move)

      expect(response.body).not_to include("Secret Lamp")
      expect(response.body).to include(I18n.t("find_lists.show.empty.title"))
    end
  end

  describe "POST/DELETE pin toggles" do
    it "pins over turbo_stream, replacing every toggle variant, the pill and the list, with a toast" do
      box = create(:box, move:)
      item = create(:item, move:, box:, name: "Kettle")

      post move_find_list_pin_path(move, item_id: item.id), as: :turbo_stream

      aggregate_failures do
        expect(FindListEntry.where(move:, user_id: user.id, item:)).to exist
        expect(response.body).to include(%(target="#{Components::FindLists::Toggle.dom_id(item)}"))
        expect(response.body).to include(%(target="#{Components::FindLists::Toggle.dom_id(item, variant: :labeled)}"))
        expect(response.body).to include(%(target="#{Components::FindLists::Toggle.dom_id(item, variant: :chip)}"))
        expect(response.body).to include(%(target="#{Components::FindLists::SearchLink::ID}"))
        expect(response.body).to include(%(target="#{Components::FindLists::List::ID}"))
        expect(response.body).to include(I18n.t("find_lists.search_link", count: 1))
        # UX rule 1: the pin lands off-screen, so it confirms with a LINKING toast.
        expect(response.body).to include(I18n.t("find_lists.flash.pinned", name: "Kettle"))
        expect(response.body).to include(I18n.t("find_lists.flash.view"))
      end
    end

    it "keeps the pinned toggle state on an item update validation re-render (Codex #733)" do
      box = create(:box, move:)
      item = create(:item, :manual, move:, box:, name: "Kettle")
      create(:find_list_entry, move:, user:, item:)

      patch move_item_path(move, item), params: { item: { name: "" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t("find_lists.toggle.on_list"))
      expect(response.body).not_to include(I18n.t("find_lists.toggle.add_short"))
    end

    it "unpins over turbo_stream and falls back to a list redirect for HTML" do
      box = create(:box, move:)
      item = create(:item, move:, box:, name: "Kettle")
      create(:find_list_entry, move:, user:, item:)

      delete move_find_list_unpin_path(move, item_id: item.id)

      expect(response).to redirect_to(move_find_list_path(move))
      expect(FindListEntry.where(move:, user_id: user.id)).to be_empty
    end

    it "404s pinning a foreign or discarded item" do
      foreign_move = create(:move, created_by: create(:user))
      foreign_item = create(:item, move: foreign_move, box: create(:box, move: foreign_move))

      post move_find_list_pin_path(move, item_id: foreign_item.id)
      expect(response).to have_http_status(:not_found)

      discarded = create(:item, move:, box: create(:box, move:))
      discarded.discard!
      post move_find_list_pin_path(move, item_id: discarded.id)
      expect(response).to have_http_status(:not_found)
    end

    it "keeps the pill count in step with the visible list when a pinned item is soft-deleted" do
      box = create(:box, move:)
      doomed = create(:item, move:, box:, name: "Doomed Lamp")
      create(:find_list_entry, move:, user:, item: doomed)
      doomed.discard!

      get move_search_path(move)

      expect(response.body).not_to include(I18n.t("find_lists.search_link", count: 1))
    end

    it "lets a viewer pin on someone else's move" do
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)
      box = create(:box, move:)
      item = create(:item, move:, box:, name: "Kettle")

      post move_find_list_pin_path(move, item_id: item.id)

      expect(response).to redirect_to(move_find_list_path(move))
      expect(FindListEntry.where(move:, user_id: viewer.id, item:)).to exist
    end

    # #732: the toggle renders the state actually in the DB after the action,
    # never the intended one. A concurrent toggle from another tab/device is
    # simulated by running the opposite mutation right after the action.
    def toggle_stream(item, variant)
      target = Components::FindLists::Toggle.dom_id(item, variant:)
      response.body[%r{<turbo-stream action="replace" target="#{target}">.*?</turbo-stream>}m].to_s
    end

    # Every toggle variant must carry the DB state. Pin and unpin share one URL
    # (POST vs DELETE), so the state shows as the button_to method override:
    # the pinned control submits `_method=delete`, the unpinned one does not.
    def expect_toggles(item, pinned:)
      delete_override = %(name="_method" value="delete")
      Components::FindLists::Toggle::VARIANTS.each do |variant|
        stream = toggle_stream(item, variant)
        expect(stream).to include(%(action="#{move_find_list_pin_path(move, item_id: item.id)}"))
        pinned ? expect(stream).to(include(delete_override)) : expect(stream).not_to(include(delete_override))
      end
    end

    context "when a concurrent toggle lands between the action and the render (#732)" do
      let(:item) { create(:item, move:, box: create(:box, move:), name: "Kettle") }
      let(:entries) { FindListEntry.where(move:, user_id: user.id, item:) }

      # Wraps the real action so `race` runs right after it commits — the
      # other device's opposite toggle landing before this request renders.
      def race_after(action_class, race)
        allow(action_class).to receive(:new).and_wrap_original do |original|
          original.call.tap do |action|
            allow(action).to(receive(:call).and_wrap_original { |call, **kwargs| call.call(**kwargs).tap { race.call } })
          end
        end
      end

      it "renders the unpinned control, without the pinned toast, when another tab unpinned" do
        race_after(FindLists::Pin, -> { entries.delete_all })

        post move_find_list_pin_path(move, item_id: item.id), as: :turbo_stream

        aggregate_failures do
          expect(entries).to be_empty
          expect_toggles(item, pinned: false)
          expect(response.body).not_to include(I18n.t("find_lists.search_link", count: 1))
          expect(response.body).not_to include(I18n.t("find_lists.flash.pinned", name: "Kettle"))
        end
      end

      it "renders the pinned control when another tab re-pinned during the unpin" do
        create(:find_list_entry, move:, user:, item:)
        race_after(FindLists::Unpin, -> { create(:find_list_entry, move:, user:, item:) })

        delete move_find_list_unpin_path(move, item_id: item.id), as: :turbo_stream

        aggregate_failures do
          expect(entries).to exist
          expect_toggles(item, pinned: true)
          expect(response.body).to include(I18n.t("find_lists.search_link", count: 1))
        end
      end
    end

    # #873: the response must come from ONE read. The other device's opposite
    # toggle lands right AFTER the response's snapshot read — every surface
    # (control, toast, badge, list) must still agree with that one snapshot,
    # never mix it with a later read.
    context "when a concurrent toggle lands after the response's read (#873)" do
      let(:item) { create(:item, move:, box: create(:box, move:), name: "Kettle") }
      let(:entries) { FindListEntry.where(move:, user_id: user.id, item:) }
      let(:list_body) { response.body[%r{<turbo-stream action="replace" target="find-list">.*?</turbo-stream>}m].to_s }

      def race_after_snapshot(race)
        allow(FindListEntry).to receive(:snapshot_for).and_wrap_original do |original, *args|
          original.call(*args).tap { race.call }
        end
      end

      it "renders pinned everywhere, with the toast, when another tab unpins after the read" do
        race_after_snapshot(-> { entries.delete_all })

        post move_find_list_pin_path(move, item_id: item.id), as: :turbo_stream

        aggregate_failures do
          expect(entries).to be_empty # the race really landed
          expect(FindListEntry).to have_received(:snapshot_for).once
          expect_toggles(item, pinned: true)
          expect(response.body).to include(I18n.t("find_lists.flash.pinned", name: "Kettle"))
          expect(response.body).to include(I18n.t("find_lists.search_link", count: 1))
          expect(list_body).to include("Kettle")
        end
      end

      it "renders unpinned everywhere when another tab re-pins after the read" do
        create(:find_list_entry, move:, user:, item:)
        race_after_snapshot(-> { create(:find_list_entry, move:, user:, item:) })

        delete move_find_list_unpin_path(move, item_id: item.id), as: :turbo_stream

        aggregate_failures do
          expect(entries).to exist # the race really landed
          expect(FindListEntry).to have_received(:snapshot_for).once
          expect_toggles(item, pinned: false)
          expect(response.body).not_to include(I18n.t("find_lists.search_link", count: 1))
          expect(list_body).not_to include("Kettle")
          expect(list_body).to include(I18n.t("find_lists.show.empty.title"))
        end
      end
    end

    context "when the action fails (#732)" do
      let(:item) { create(:item, move:, box: create(:box, move:), name: "Kettle") }

      def fail_action(action_class, error)
        allow(action_class).to receive(:new)
          .and_return(instance_double(action_class, call: Dry::Monads::Failure(error)))
      end

      it "renders the real (unpinned) state plus an error toast on a failed pin" do
        fail_action(FindLists::Pin, :foreign_item)

        post move_find_list_pin_path(move, item_id: item.id), as: :turbo_stream

        aggregate_failures do
          expect(response).to have_http_status(:unprocessable_content)
          expect_toggles(item, pinned: false)
          expect(response.body).to include(I18n.t("find_lists.flash.pin_failed", name: "Kettle"))
          expect(response.body).not_to include(I18n.t("find_lists.flash.pinned", name: "Kettle"))
          expect(response.body).not_to include(I18n.t("find_lists.flash.view"))
        end
      end

      it "renders the real (still pinned) state plus an error toast on a failed unpin" do
        create(:find_list_entry, move:, user:, item:)
        fail_action(FindLists::Unpin, :boom)

        delete move_find_list_unpin_path(move, item_id: item.id), as: :turbo_stream

        aggregate_failures do
          expect(response).to have_http_status(:unprocessable_content)
          expect_toggles(item, pinned: true)
          expect(response.body).to include(I18n.t("find_lists.search_link", count: 1))
          expect(response.body).to include(I18n.t("find_lists.flash.unpin_failed", name: "Kettle"))
        end
      end

      it "redirects to the list with the alert for HTML (pin and unpin)" do
        fail_action(FindLists::Pin, :foreign_item)

        post move_find_list_pin_path(move, item_id: item.id)

        expect(response).to redirect_to(move_find_list_path(move))
        expect(flash[:alert]).to eq(I18n.t("find_lists.flash.pin_failed", name: "Kettle"))

        fail_action(FindLists::Unpin, :boom)
        delete move_find_list_unpin_path(move, item_id: item.id)

        expect(response).to redirect_to(move_find_list_path(move))
        expect(flash[:alert]).to eq(I18n.t("find_lists.flash.unpin_failed", name: "Kettle"))
      end
    end

    it "lets a member pin on an archived move (personal rows only)" do
      archived = create(:move, :archived, created_by: user)
      item = create(:item, move: archived, box: create(:box, move: archived), name: "Kettle")

      post move_find_list_pin_path(archived, item_id: item.id)

      expect(FindListEntry.where(move: archived, user_id: user.id, item:)).to exist
    end
  end

  describe "PATCH mark found / restore" do
    it "marks a pinned item found over turbo_stream even on a sealed box" do
      box = create(:box, move:, status: "sealed")
      item = create(:item, move:, box:, name: "Face Cream")
      create(:item, move:, box:, name: "Towels") # more remain — open only, no auto-complete (#755)
      create(:find_list_entry, move:, user:, item:)

      patch move_find_list_mark_found_path(move, item_id: item.id), as: :turbo_stream

      aggregate_failures do
        expect(item.reload.presence_state).to eq("removed")
        # #738: retrieving from a sealed box opens it for unpacking, and the
        # off-screen secondary mutation surfaces with a linking toast.
        expect(box.reload.status).to eq("unpacking")
        expect(response.body).to include(I18n.t("find_lists.flash.box_opened", number: box.padded_number))
        expect(response.body).to include(I18n.t("find_lists.flash.view_box"))
        expect(response.body).to include(move_box_path(move, box))
        expect(response.body).to include(%(target="#{Components::FindLists::List::ID}"))
        expect(response.body).to include("line-through").and include(I18n.t("find_lists.show.found"))
        expect(response.body).to include(I18n.t("find_lists.show.found_count", found: 1, total: 1))
      end
    end

    it "derives the toast from the box's reality when the opener lost the completion race (#756 R6)" do
      box = create(:box, move:, status: "sealed")
      item = create(:item, move:, box:, name: "Face Cream")
      create(:find_list_entry, move:, user:, item:)
      raced = instance_double(FindLists::MarkFound)
      allow(FindLists::MarkFound).to receive(:new).and_return(raced)
      allow(raced).to receive(:call) do
        box.update!(status: "unpacked") # a concurrent found completed the box this tap opened
        Dry::Monads::Success(item: item, opened_box: box, completed_box: nil)
      end

      patch move_find_list_mark_found_path(move, item_id: item.id), as: :turbo_stream

      expect(response.body).to include(I18n.t("find_lists.flash.box_unpacked", number: box.padded_number))
      expect(response.body).not_to include(I18n.t("find_lists.flash.box_opened", number: box.padded_number))
    end

    it "marks the box unpacked when the found item was its last (#755) — one toast, the terminal fact" do
      box = create(:box, move:, status: "sealed")
      item = create(:item, move:, box:, name: "Face Cream")
      create(:find_list_entry, move:, user:, item:)

      patch move_find_list_mark_found_path(move, item_id: item.id), as: :turbo_stream

      aggregate_failures do
        expect(box.reload.status).to eq("unpacked")
        expect(response.body).to include(I18n.t("find_lists.flash.box_unpacked", number: box.padded_number))
        expect(response.body).not_to include(I18n.t("find_lists.flash.box_opened", number: box.padded_number))
        expect(response.body).to include(I18n.t("find_lists.flash.view_box"))
        expect(response.body).to include(move_box_path(move, box))
      end
    end

    it "restores a found item back into its box" do
      box = create(:box, move:, status: "unpacking")
      item = create(:item, move:, box:, name: "Face Cream", presence_state: "removed")
      create(:find_list_entry, move:, user:, item:)

      patch move_find_list_restore_path(move, item_id: item.id), as: :turbo_stream

      aggregate_failures do
        expect(item.reload.presence_state).to eq("in_box")
        expect(response.body).to include(%(target="#{Components::FindLists::List::ID}"))
        expect(response.body).not_to include("line-through")
      end
    end

    it "falls back to a list redirect for HTML" do
      box = create(:box, move:)
      item = create(:item, move:, box:, name: "Face Cream")
      create(:find_list_entry, move:, user:, item:)

      patch move_find_list_mark_found_path(move, item_id: item.id)

      expect(response).to redirect_to(move_find_list_path(move))
      expect(item.reload.presence_state).to eq("removed")
    end

    it "carries the box-opened linking toast across the no-JS redirect" do
      box = create(:box, move:, status: "sealed")
      item = create(:item, move:, box:, name: "Face Cream")
      create(:item, move:, box:, name: "Towels") # more remain — open only, no auto-complete (#755)
      create(:find_list_entry, move:, user:, item:)

      patch move_find_list_mark_found_path(move, item_id: item.id)
      follow_redirect!

      aggregate_failures do
        expect(response.body).to include(I18n.t("find_lists.flash.box_opened", number: box.padded_number))
        expect(response.body).to include(I18n.t("find_lists.flash.view_box"))
        expect(response.body).to include(move_box_path(move, box))
      end
    end

    it "refuses a viewer (shared-Item mutation, unlike the personal pin)" do
      viewer = create(:user)
      create(:move_membership, move:, user: viewer, role: "viewer")
      stub_current_user(viewer)
      box = create(:box, move:)
      item = create(:item, move:, box:, name: "Face Cream")
      create(:find_list_entry, move:, user: viewer, item:)

      patch move_find_list_mark_found_path(move, item_id: item.id)

      expect(response).to have_http_status(:forbidden)
      expect(item.reload.presence_state).to eq("in_box")
    end

    it "redirects with the read-only alert on an archived move" do
      archived = create(:move, :archived, created_by: user)
      item = create(:item, move: archived, box: create(:box, move: archived), name: "Face Cream")
      create(:find_list_entry, move: archived, user:, item:)

      patch move_find_list_mark_found_path(archived, item_id: item.id)

      aggregate_failures do
        expect(response).to redirect_to(move_find_list_path(archived))
        expect(flash[:alert]).to eq(I18n.t("moves.archived_alert"))
        expect(item.reload.presence_state).to eq("in_box")
      end
    end

    it "404s a foreign item" do
      foreign_move = create(:move, created_by: create(:user))
      foreign_item = create(:item, move: foreign_move, box: create(:box, move: foreign_move))

      patch move_find_list_mark_found_path(move, item_id: foreign_item.id)

      expect(response).to have_http_status(:not_found)
    end

    # Codex #736: the phase bypass is justified by "retrieving this pinned
    # item", so an unpinned item (stale form or crafted URL) must not flip —
    # the response just re-renders reality.
    it "never marks an unpinned item, streaming the current list instead" do
      box = create(:box, move:, status: "sealed")
      item = create(:item, move:, box:, name: "Face Cream")

      patch move_find_list_mark_found_path(move, item_id: item.id), as: :turbo_stream

      aggregate_failures do
        expect(item.reload.presence_state).to eq("in_box")
        expect(response.body).to include(%(target="#{Components::FindLists::List::ID}"))
      end

      item.update!(presence_state: "removed")
      patch move_find_list_restore_path(move, item_id: item.id), as: :turbo_stream

      expect(item.reload.presence_state).to eq("removed")
    end

    it "never restores into an unpacked box (stale form), streaming the current list" do
      box = create(:box, move:, status: "unpacked")
      item = create(:item, move:, box:, name: "Face Cream", presence_state: "removed")
      create(:find_list_entry, move:, user:, item:)

      patch move_find_list_restore_path(move, item_id: item.id), as: :turbo_stream

      aggregate_failures do
        expect(item.reload.presence_state).to eq("removed")
        expect(response.body).to include(%(target="#{Components::FindLists::List::ID}"))
      end
    end
  end

  describe "DELETE /moves/:move_id/find_list/found" do
    it "clears struck entries with a toast and leaves live ones" do
      box = create(:box, move:)
      live = create(:find_list_entry, move:, user:, item: create(:item, move:, box:, name: "Live"))
      create(:find_list_entry, move:, user:,
                               item: create(:item, move:, box:, name: "Found", presence_state: "removed"))

      delete move_find_list_clear_found_path(move), as: :turbo_stream

      aggregate_failures do
        expect(response.body).to include(%(target="#{Components::FindLists::List::ID}"))
        expect(response.body).to include(I18n.t("find_lists.flash.cleared", count: 1))
        expect(FindListEntry.where(move:, user_id: user.id)).to contain_exactly(live)
      end
    end
  end
end
