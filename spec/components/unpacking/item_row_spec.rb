# frozen_string_literal: true

require "rails_helper"

# #1109 — every checklist row names its action for assistive tech, as a real
# aria-label (button_to does not dasherize an `aria_label:` key).
RSpec.describe Components::Unpacking::ItemRow do
  let(:move) { build_stubbed(:move) }
  let(:box) { build_stubbed(:box, move:) }
  let(:item) { build_stubbed(:item, move:, box:, name: "Kettle") }

  def button_for(variant)
    html = ApplicationController.render(
      described_class.new(item:, move:, box:, variant:, editable: true), layout: false
    )
    Nokogiri::HTML.fragment(html).at_css("button")
  end

  it "labels a Remaining row \"Unpack <name>\"" do
    button = button_for(:remaining)
    expect(button["aria-label"]).to eq(I18n.t("unpacking.unpack", name: "Kettle"))
    expect(button.attributes).not_to have_key("aria_label")
  end

  it "labels an Unpacked row \"Restore <name>\"" do
    button = button_for(:unpacked)
    expect(button["aria-label"]).to eq(I18n.t("unpacking.restore", name: "Kettle"))
    expect(button.attributes).not_to have_key("aria_label")
  end
end
