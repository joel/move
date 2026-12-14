# frozen_string_literal: true

require "rails_helper"

# #1109 — the sticky progress card's live regions and its one-line
# "Unpacked <name>" + Undo status. Rendered through ApplicationController
# (the broadcast path), which gives button_to and the route helpers a real
# view context.
RSpec.describe Components::Unpacking::ProgressCard do
  let(:move) { build_stubbed(:move) }
  let(:box) { build_stubbed(:box, move:) }
  let(:item) { build_stubbed(:item, move:, box:, name: "Kettle") }

  def render_card(**)
    html = ApplicationController.render(described_class.new(remaining_count: 2, total: 5, **), layout: false)
    Nokogiri::HTML.fragment(html)
  end

  def live_region?(node)
    node["role"] == "status" && node["aria-live"] == "polite" && node["aria-atomic"] == "true"
  end

  def status_region(doc) = doc.at_css("##{described_class::STATUS_ID}")
  def undo_form(doc) = doc.at_css("form[action]")

  context "without a last unpacked item" do
    let(:doc) { render_card }

    it "puts the count in a polite live region" do
      count = doc.at_css("##{described_class::COUNT_ID}")
      expect(live_region?(count)).to be(true)
      expect(count.text).to eq(I18n.t("unpacking.remaining_count", count: 2, total: 5))
    end

    it "keeps an empty status live region, with no Undo and no spacing" do
      status = status_region(doc)
      aggregate_failures do
        expect(live_region?(status)).to be(true)
        expect(status.text).to be_empty
        expect(status.parent["class"]).to be_nil
        expect(undo_form(doc)).to be_nil
        expect(doc.css("button")).to be_empty
      end
    end
  end

  context "with a last unpacked item on an editable checklist" do
    let(:doc) { render_card(last_unpacked: item, move:, box:, editable: true) }

    it "names the item in the status live region" do
      expect(status_region(doc).text).to eq(I18n.t("unpacking.status.unpacked", name: "Kettle"))
      expect(status_region(doc).parent["class"]).to include("mt-3")
    end

    it "offers an Undo that PATCHes restore and hands focus to the restored row" do
      form = undo_form(doc)
      aggregate_failures do
        expect(form["action"]).to eq(Rails.application.routes.url_helpers
                                       .move_box_unpacking_restore_path(move, box, item))
        expect(form.at_css("input[name=_method]")["value"]).to eq("patch")
        expect(form["data-refocus-to"]).to eq(Components::Unpacking::ItemRow.dom_id(item, :remaining))
        expect(form.at_css("button")["aria-label"])
          .to eq(I18n.t("unpacking.status.undo_label", name: "Kettle"))
        expect(form.at_css("button").text).to eq(I18n.t("unpacking.undo"))
      end
    end

    it "keeps the Undo outside the live region, so only the status is announced" do
      expect(status_region(doc).at_css("button, form")).to be_nil
    end
  end

  context "with a last unpacked item on a read-only checklist" do
    let(:doc) { render_card(last_unpacked: item, move:, box:, editable: false) }

    it "shows no status text and no Undo" do
      aggregate_failures do
        expect(status_region(doc).text).to be_empty
        expect(undo_form(doc)).to be_nil
        expect(doc.css("button")).to be_empty
      end
    end
  end
end
