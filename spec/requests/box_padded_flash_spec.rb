# frozen_string_literal: true

require "rails_helper"

# #1086 — the lifecycle toasts must name a box the way its printed label does
# (Box#padded_number, "007"), not by the raw stored number ("7").
RSpec.describe "Box padded names in lifecycle flashes (#1086)" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  it "names the new box 007 in the created toast" do
    post move_boxes_path(move), params: { box: { number: "7" } }

    expect(flash[:notice]).to eq("Box 007 was added.")
  end

  it "names the copy by its padded number in the duplicated toast" do
    source = create(:box, move:, number: "7", length_cm: 40, width_cm: 30, height_cm: 30)

    post duplicate_move_box_path(move, source)

    copy = move.boxes.where.not(id: source.id).sole
    expect(flash[:notice]).to eq("Box #{copy.padded_number} was added with the same dimensions.")
  end

  it "names the box 007 in the updated toast" do
    box = create(:box, move:, number: "7")

    patch move_box_path(move, box), params: { box: { number: "7" } }

    expect(flash[:notice]).to eq("Box 007 was updated.")
  end

  it "names the box 007 in the deleted toast" do
    box = create(:box, move:, number: "7")

    delete move_box_path(move, box)

    expect(flash[:notice]).to eq("Box 007 was deleted.")
  end
end
