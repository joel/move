# frozen_string_literal: true

require "rails_helper"

# #1029: the Boxes home card's micro-bar shows unpack progress for a box being
# unpacked instead of a full "packed" bar; other states keep today's bar.
RSpec.describe "Boxes home — unpack progress (#1029)" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  #: (untyped) -> untyped
  def card_for(box)
    response.parsed_body.at_css(%(a[href="#{move_box_path(move, box)}"]))
  end

  #: (untyped) -> [String, String]
  def bar_for(box)
    bar = card_for(box).at_css('[role="progressbar"]')
    [bar["aria-valuenow"], bar["aria-valuemax"]]
  end

  it "drives an unpacking box's bar by unpacked / total items" do
    box = create(:box, move:, number: "1", status: "unpacking")
    create_list(:item, 3, move:, box:, presence_state: "removed")
    create_list(:item, 7, move:, box:, presence_state: "in_box")

    get move_boxes_path(move)

    aggregate_failures do
      expect(bar_for(box)).to eq(%w[3 10])
      expect(card_for(box).text).to include("3 of 10 unpacked")
    end
  end

  it "ignores soft-deleted items in the unpack ratio" do
    box = create(:box, move:, number: "1", status: "unpacking")
    create(:item, move:, box:, presence_state: "removed")
    create(:item, move:, box:, presence_state: "in_box")
    create(:item, move:, box:, presence_state: "removed").discard

    get move_boxes_path(move)

    expect(card_for(box).text).to include("1 of 2 unpacked")
  end

  it "shows a full bar for an unpacked box" do
    box = create(:box, move:, number: "1", status: "unpacked")
    create(:item, move:, box:, presence_state: "removed")

    get move_boxes_path(move)

    expect(bar_for(box)).to eq(%w[100 100])
  end

  it "keeps the empty bar and item count for a packing box" do
    box = create(:box, move:, number: "1", status: "packing")
    create_list(:item, 2, move:, box:)

    get move_boxes_path(move)

    aggregate_failures do
      expect(bar_for(box)).to eq(%w[0 100])
      expect(card_for(box).text).to include("2 items")
      expect(card_for(box).text).not_to include("unpacked")
    end
  end

  it "keeps the full bar and item count for a sealed box" do
    box = create(:box, move:, number: "1", status: "sealed")
    create_list(:item, 2, move:, box:)

    get move_boxes_path(move)

    aggregate_failures do
      expect(bar_for(box)).to eq(%w[100 100])
      expect(card_for(box).text).to include("2 items")
      expect(card_for(box).text).not_to include("unpacked")
    end
  end

  it "counts every unpacking box in one grouped query, not one per card" do
    2.times do |i|
      box = create(:box, move:, number: (i + 1).to_s, status: "unpacking")
      create(:item, move:, box:, presence_state: "removed")
    end
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("FILTER (WHERE") }

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get move_boxes_path(move) }

    expect(queries.grep(/presence_state = 'removed'/).size).to eq(1)
  end

  # #1038: with a room filter only the filtered boxes render, so the grouped
  # count must cover only those, not every unpacking box in the Move.
  it "counts only the unpacking boxes the room filter shows" do
    kitchen = create(:room, move:, name: "Kitchen")
    garage = create(:room, move:, name: "Garage")
    shown = create(:box, move:, number: "1", room: kitchen, status: "unpacking")
    hidden = create(:box, move:, number: "2", room: garage, status: "unpacking")
    [shown, hidden].each { |box| create(:item, move:, box:, presence_state: "removed") }
    allow(Views::Boxes::Index).to receive(:new).and_call_original

    get move_boxes_path(move, room_id: kitchen.id)

    expect(Views::Boxes::Index).to have_received(:new)
      .with(hash_including(unpack_counts: { shown.id => [1, 1] }))
  end
end
