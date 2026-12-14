require "rails_helper"

# #1109 — the E3 checklist's tap feedback. Unpacking a row streams it out and
# re-renders the Unpacked section far below, so the sticky progress card
# carries ONE replaceable "Unpacked <name>" line with an Undo (the existing
# restore), the count sits in a polite live region that survives the stream
# (morph keeps the node), and every row has an accessible name.
RSpec.describe "Unpacking checklist status line (#1109)" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }
  let(:box) { create(:box, :with_room, move:, status: "unpacking") }
  let(:card_id) { Components::Unpacking::ProgressCard::ID }
  let(:status_text) { ERB::Util.h(I18n.t("unpacking.status.unpacked", name: "Kettle")) }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  def progress_stream(body)
    body[%r{<turbo-stream[^>]*target="#{card_id}".*?</turbo-stream>}m]
  end

  describe "row labels" do
    it "names a Remaining row \"Unpack <name>\" and an Unpacked row \"Restore <name>\"" do
      create(:item, move:, box:, name: "Kettle", presence_state: "in_box")
      create(:item, move:, box:, name: "Lamp", presence_state: "removed")

      get move_box_unpacking_path(move, box)

      expect(response.body)
        .to include(%(aria-label="#{I18n.t("unpacking.unpack", name: "Kettle")}"))
        .and include(%(aria-label="#{I18n.t("unpacking.restore", name: "Lamp")}"))
    end
  end

  describe "GET checklist" do
    it "puts the count in a polite live region and shows no status line or Undo" do
      create(:item, move:, box:, name: "Kettle", presence_state: "in_box")
      create(:item, move:, box:, name: "Lamp", presence_state: "removed")

      get move_box_unpacking_path(move, box)

      body = response.body
      aggregate_failures do
        expect(body).to match(/<[^>]*role="status"[^>]*aria-live="polite"[^>]*>\s*#{I18n.t("unpacking.remaining_count", count: 1, total: 2)}/)
        expect(body).not_to include(I18n.t("unpacking.status.unpacked", name: "Lamp"))
        expect(body).not_to include(I18n.t("unpacking.status.undo_label", name: "Lamp"))
      end
    end
  end

  describe "PATCH remove as Turbo Stream" do
    it "morphs the progress card with \"Unpacked <name>\" and an Undo that posts restore" do
      item = create(:item, move:, box:, name: "Kettle", presence_state: "in_box")
      create(:item, move:, box:, name: "Mug", presence_state: "in_box")

      patch move_box_unpacking_remove_path(move, box, item), as: :turbo_stream

      card = progress_stream(response.body)
      aggregate_failures do
        expect(card).to match(/action="replace"[^>]*method="morph"|method="morph"[^>]*action="replace"/)
        expect(card).to include(status_text)
        expect(card).to include(%(action="#{move_box_unpacking_restore_path(move, box, item)}"))
        expect(card).to include(%(aria-label="#{I18n.t("unpacking.status.undo_label", name: "Kettle")}"))
        # Focus follows the item back to its restored Remaining row.
        expect(card).to include(%(data-refocus-to="#{Components::Unpacking::ItemRow.dom_id(item, :remaining)}"))
        expect(card).to include(I18n.t("unpacking.remaining_count", count: 1, total: 2))
        expect(card.scan('role="status"').size).to eq(2)
      end
    end

    it "replaces the line on the next tap: only the latest item is named" do
      kettle = create(:item, move:, box:, name: "Kettle", presence_state: "removed")
      mug = create(:item, move:, box:, name: "Mug", presence_state: "in_box")
      create(:item, move:, box:, name: "Lamp", presence_state: "in_box")

      patch move_box_unpacking_remove_path(move, box, mug), as: :turbo_stream

      card = progress_stream(response.body)
      expect(card).to include(ERB::Util.h(I18n.t("unpacking.status.unpacked", name: "Mug")))
      expect(card).not_to include(move_box_unpacking_restore_path(move, box, kettle))
    end

    it "sends no toast for a successful tap" do
      item = create(:item, move:, box:, name: "Kettle", presence_state: "in_box")
      create(:item, move:, box:, presence_state: "in_box")

      patch move_box_unpacking_remove_path(move, box, item), as: :turbo_stream

      expect(response.body).not_to include(%(target="toasts"))
    end

    it "shows no status line when the remove is refused" do
      item = create(:item, move:, box:, name: "Kettle", presence_state: "in_box")
      create(:item, move:, box:, presence_state: "in_box")
      refused = instance_double(Items::Unpack, call: Dry::Monads::Failure(:wrong_phase))
      allow(Items::Unpack).to receive(:new).and_return(refused)

      patch move_box_unpacking_remove_path(move, box, item), as: :turbo_stream

      expect(progress_stream(response.body)).not_to include(status_text)
    end

    it "leaves the box-detail grid (origin=box) without the checklist card" do
      item = create(:item, move:, box:, name: "Kettle", presence_state: "in_box")
      create(:item, move:, box:, presence_state: "in_box")

      patch move_box_unpacking_remove_path(move, box, item, params: { origin: "box" }), as: :turbo_stream

      expect(response.body).not_to include(card_id)
    end
  end

  describe "PATCH restore (Undo) as Turbo Stream" do
    it "returns the item to Remaining and clears the status line" do
      item = create(:item, move:, box:, name: "Kettle", presence_state: "removed")
      create(:item, move:, box:, name: "Mug", presence_state: "in_box")

      patch move_box_unpacking_restore_path(move, box, item), as: :turbo_stream

      card = progress_stream(response.body)
      aggregate_failures do
        expect(item.reload.presence_state).to eq("in_box")
        expect(card).to include('method="morph"')
        expect(card).not_to include(status_text)
        expect(card).not_to include(move_box_unpacking_restore_path(move, box, item))
        expect(card).to include(I18n.t("unpacking.remaining_count", count: 2, total: 2))
      end
    end
  end
end
