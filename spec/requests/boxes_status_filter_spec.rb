# frozen_string_literal: true

require "rails_helper"

# #1008: the Boxes home filters by status (`?status=`) through a chip row next
# to the room filter. Only statuses with boxes get a chip (UX rule 3), each with
# its count; the filter keeps the active room and sort, and they keep it (rule 4).
RSpec.describe "Boxes home — status filter (#1008)" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  #: () -> untyped
  def status_row
    response.parsed_body.at_css(%([aria-label="#{I18n.t("boxes.filters.status_label")}"]))
  end

  #: () -> Array[String]
  def status_chip_labels
    status_row.css("a").map { |link| link.text.squish }
  end

  #: (untyped) -> untyped
  def card_for(box)
    response.parsed_body.at_css(%(a[href="#{move_box_path(move, box)}"]))
  end

  it "lists only boxes with the requested status" do
    sealed = create(:box, move:, number: "1", status: "sealed")
    packing = create(:box, move:, number: "2", status: "packing")

    get move_boxes_path(move, status: "sealed")

    aggregate_failures do
      expect(card_for(sealed)).to be_present
      expect(card_for(packing)).to be_nil
    end
  end

  it "treats an unknown status as no filter" do
    sealed = create(:box, move:, number: "1", status: "sealed")
    packing = create(:box, move:, number: "2", status: "packing")

    get move_boxes_path(move, status: "lost'; DROP TABLE boxes; --")

    aggregate_failures do
      expect(response).to have_http_status(:ok)
      expect(card_for(sealed)).to be_present
      expect(card_for(packing)).to be_present
      expect(status_row.at_css('a[aria-current="true"]').text.squish)
        .to eq(I18n.t("boxes.filters.any_status"))
    end
  end

  it "combines the room and status filters" do
    kitchen = create(:room, move:, name: "Kitchen")
    garage = create(:room, move:, name: "Garage")
    match = create(:box, move:, number: "1", room: kitchen, status: "sealed")
    other_status = create(:box, move:, number: "2", room: kitchen, status: "packing")
    other_room = create(:box, move:, number: "3", room: garage, status: "sealed")

    get move_boxes_path(move, room_id: kitchen.id, status: "sealed")

    aggregate_failures do
      expect(card_for(match)).to be_present
      expect(card_for(other_status)).to be_nil
      expect(card_for(other_room)).to be_nil
    end
  end

  it "shows a chip only for statuses that have boxes, with counts" do
    create_list(:box, 2, move:, status: "sealed")
    create(:box, move:, status: "unpacking")

    get move_boxes_path(move)

    # "To unpack" statuses lead (UX rule 2); packing/in_transit/unpacked have
    # no box so they get no chip (UX rule 3).
    expect(status_chip_labels).to eq(
      [I18n.t("boxes.filters.any_status"), "Sealed · 2", "Unpacking · 1"]
    )
  end

  it "counts statuses within the active room filter from one grouped query" do
    kitchen = create(:room, move:, name: "Kitchen")
    create(:box, move:, room: kitchen, status: "sealed")
    create(:box, move:, room: create(:room, move:, name: "Garage"), status: "in_transit")
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("GROUP BY") }

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      get move_boxes_path(move, room_id: kitchen.id)
    end

    aggregate_failures do
      expect(status_chip_labels).to eq([I18n.t("boxes.filters.any_status"), "Sealed · 1"])
      expect(queries.grep(/GROUP BY "boxes"\."status"/).size).to eq(1)
    end
  end

  it "marks the active chip selected and links back to all statuses" do
    create(:box, move:, status: "sealed")

    get move_boxes_path(move, status: "sealed")

    selected = status_row.at_css('a[aria-current="true"]')
    clear = status_row.css("a").find { |a| a.text.squish == I18n.t("boxes.filters.any_status") }
    aggregate_failures do
      expect(selected.text.squish).to eq("Sealed · 1")
      expect(clear["href"]).to eq(move_boxes_path(move))
      expect(clear["aria-current"]).to be_nil
    end
  end

  it "keeps the selected status chip even when the room has none of it" do
    kitchen = create(:room, move:, name: "Kitchen")
    create(:box, move:, room: kitchen, status: "packing")
    create(:box, move:, room: create(:room, move:, name: "Garage"), status: "sealed")

    get move_boxes_path(move, room_id: kitchen.id, status: "sealed")

    aggregate_failures do
      expect(status_row.at_css('a[aria-current="true"]').text.squish).to eq("Sealed · 0")
      expect(response.body).to include(I18n.t("boxes.empty.filtered_title"))
    end
  end

  it "keeps the sort on the filtered empty state's Clear filter (#1044)" do
    kitchen = create(:room, move:, name: "Kitchen")
    create(:box, move:, room: kitchen, status: "packing")

    get move_boxes_path(move, room_id: kitchen.id, status: "sealed", sort: "weight")

    clear = response.parsed_body.css("a").find { |a| a.text.squish == I18n.t("boxes.filters.clear") }
    expect(clear["href"]).to eq(move_boxes_path(move, sort: "weight"))
  end

  # Faceting goes both ways (Codex on #1042): a room with no box of the active
  # status gets no chip, but the selected room stays so it can be cleared.
  it "shows room chips only for rooms holding boxes of the active status" do
    kitchen = create(:room, move:, name: "Kitchen")
    garage = create(:room, move:, name: "Garage")
    attic = create(:room, move:, name: "Attic")
    create(:box, move:, room: kitchen, status: "sealed")
    create(:box, move:, room: garage, status: "packing")
    create(:box, move:, room: attic, status: "packing")

    get move_boxes_path(move, status: "sealed", room_id: attic.id)

    room_ids = response.body.scan(/room_id=([0-9a-f-]{36})/).flatten.uniq
    expect(room_ids).to contain_exactly(kitchen.id, attic.id)
  end

  it "keeps the active room and sort on the status chips" do
    kitchen = create(:room, move:, name: "Kitchen")
    create(:box, move:, room: kitchen, status: "sealed")

    get move_boxes_path(move, room_id: kitchen.id, sort: "weight")

    sealed = status_row.css("a").find { |a| a.text.squish.start_with?("Sealed") }
    expect(sealed["href"]).to eq(move_boxes_path(move, room_id: kitchen.id, sort: "weight",
                                                       status: "sealed"))
  end

  it "keeps the active status on the room chips and the sort control" do
    kitchen = create(:room, move:, name: "Kitchen")
    create(:box, move:, room: kitchen, status: "sealed")

    get move_boxes_path(move, status: "sealed", sort: "weight")

    body = response.parsed_body
    aggregate_failures do
      expect(body.at_css(%(a[href="#{move_boxes_path(move, room_id: kitchen.id, sort: "weight",
                                                           status: "sealed")}"]))).to be_present
      expect(body.at_css(%(a[href="#{move_boxes_path(move, sort: "weight", status: "sealed")}"])))
        .to be_present
      expect(body.at_css("form input[type=hidden][name=status]")["value"]).to eq("sealed")
    end
  end

  it "counts unpack progress only for the boxes the filters show" do
    kitchen = create(:room, move:, name: "Kitchen")
    shown = create(:box, move:, number: "1", room: kitchen, status: "unpacking")
    other_room = create(:box, move:, number: "2", status: "unpacking")
    [shown, other_room].each { |box| create(:item, move:, box:, presence_state: "removed") }
    allow(Views::Boxes::Index).to receive(:new).and_call_original

    get move_boxes_path(move, room_id: kitchen.id, status: "unpacking")

    expect(Views::Boxes::Index).to have_received(:new)
      .with(hash_including(unpack_counts: { shown.id => [1, 1] }))
  end

  it "has no unpack counts when the status filter excludes unpacking boxes" do
    box = create(:box, move:, number: "1", status: "unpacking")
    create(:item, move:, box:, presence_state: "removed")
    create(:box, move:, number: "2", status: "sealed")
    allow(Views::Boxes::Index).to receive(:new).and_call_original

    get move_boxes_path(move, status: "sealed")

    expect(Views::Boxes::Index).to have_received(:new).with(hash_including(unpack_counts: {}))
  end
end
