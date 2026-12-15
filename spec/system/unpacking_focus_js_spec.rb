# frozen_string_literal: true

require "rails_helper"

# #1030 — the E3 checklist is a keyboard tap-loop: unpacking or restoring a
# row streams that row away (turbo_stream.remove + a section replace), so the
# focused control is destroyed. Focus must land on a deliberate target, not
# fall to <body> (UX rule 5):
#   - unpack a row  → the next remaining row (previous if it was last;
#                     unpacking the only one completes the box and redirects),
#   - restore a row → that item's row in the Remaining section.
#
# Tenant/host setup mirrors review_pending_edits_js_spec.rb (a real Apartment
# tenant on `<slug>.lvh.me`, since the browser hits a separate server thread).
RSpec.describe "Unpacking checklist focus (JS)", :js do
  let(:slug) { "jsunpackfocus" }
  let(:user) { create(:user) }

  # Three in-box items (ordered by created_at) plus one already unpacked.
  let!(:seeded) do
    Apartment::Tenant.switch(slug) do
      move = create(:move, created_by: user)
      box = create(:box, move:, number: "1", status: "unpacking")
      items = %w[Plates Bowls Mugs].each_with_index.map do |name, i|
        create(:item, move:, box:, name:, presence_state: "in_box", created_at: i.minutes.from_now)
      end
      lamp = create(:item, move:, box:, name: "Lamp", presence_state: "removed")
      { move:, box:, items:, lamp: }
    end
  end

  around do |example|
    original_zone = Rails.application.config.x.tenant_zone
    original_app_host = Capybara.app_host
    original_include_port = Capybara.always_include_port

    Rails.application.config.x.tenant_zone = "lvh.me"
    Capybara.app_host = "http://#{slug}.lvh.me"
    Capybara.always_include_port = true

    Apartment::Tenant.drop(slug) if Apartment.tenant_names.include?(slug)
    Organizations::Create.new.call(name: "JS Unpack Focus Org", slug: slug, owner: user).value!

    example.run
  ensure
    Apartment::Tenant.drop(slug) if Apartment.tenant_names.include?(slug)
    Rails.application.config.x.tenant_zone = original_zone
    Capybara.app_host = original_app_host
    Capybara.always_include_port = original_include_port
  end

  def row_id(item, variant) = Components::Unpacking::ItemRow.dom_id(item, variant)
  def focused_form_id = page.evaluate_script("document.activeElement?.closest('form')?.id")

  # The hand-off lands a few frames after the stream; poll rather than sleep.
  def expect_focus_in(form_id, timeout: 3)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    sleep 0.05 until focused_form_id == form_id || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    expect(focused_form_id).to eq(form_id),
                               "focus is on #{page.evaluate_script("document.activeElement?.tagName")}"
  end

  # Keyboard activation: focus the row's button, press Enter.
  def press_row(item, variant)
    button = find("form##{row_id(item, variant)} button")
    page.execute_script("arguments[0].focus()", button)
    button.send_keys(:enter)
  end

  # Holds every fetch 600ms (past the hand-off's render window), so a second
  # submission can start while the first is still in flight.
  def hold_fetches
    page.execute_script(<<~JS)
      const fetchNow = window.fetch.bind(window)
      window.fetch = (...args) => new Promise((resolve) => setTimeout(resolve, 600)).then(() => fetchNow(...args))
    JS
  end

  before do
    login_as(user: user)
    visit move_box_unpacking_path(seeded[:move], seeded[:box])
    find("form##{row_id(seeded[:items].first, :remaining)}")
  end

  it "moves focus to the next remaining row after unpacking one" do
    plates, bowls, = seeded[:items]
    press_row(plates, :remaining)

    expect(page).to have_css("form##{row_id(plates, :unpacked)}")
    expect(page).to have_no_css("form##{row_id(plates, :remaining)}")
    expect_focus_in(row_id(bowls, :remaining))
  end

  it "moves focus to the previous row when the unpacked row was the last one" do
    _, bowls, mugs = seeded[:items]
    press_row(mugs, :remaining)

    expect(page).to have_css("form##{row_id(mugs, :unpacked)}")
    expect_focus_in(row_id(bowls, :remaining))
  end

  it "lets a keyboard user work down the box with Enter alone" do
    plates, bowls, mugs = seeded[:items]
    press_row(plates, :remaining)
    expect(page).to have_css("form##{row_id(plates, :unpacked)}")
    expect_focus_in(row_id(bowls, :remaining))

    # No re-focusing: Enter lands on whatever the hand-off focused.
    page.driver.browser.action.send_keys(:enter).perform
    expect(page).to have_css("form##{row_id(bowls, :unpacked)}")
    expect_focus_in(row_id(mugs, :remaining))
  end

  # Codex #1033 P2: a refused toggle (422 failure stream) leaves the row in
  # place, so focus returns to it, never to the sibling the hand-off names.
  it "keeps focus on the tapped row when the unpack is refused" do
    plates, = seeded[:items]
    refusal = instance_double(Items::Unpack, call: Dry::Monads::Failure(:conflict))
    allow(Items::Unpack).to receive(:new).and_return(refusal)
    press_row(plates, :remaining)

    expect(page).to have_text(I18n.t("unpacking.flash.remove_failed", name: plates.name))
    expect(page).to have_css("form##{row_id(plates, :remaining)}")
    expect_focus_in(row_id(plates, :remaining))
  end

  it "moves focus to the restored item's row in the Remaining section" do
    lamp = seeded[:lamp]
    press_row(lamp, :unpacked)

    expect(page).to have_css("form##{row_id(lamp, :remaining)}")
    expect_focus_in(row_id(lamp, :remaining))
  end

  # #1109 — the sticky card's "Unpacked <name>" line + Undo. The card is
  # morphed, so its live-region nodes survive every stream (a replaced node
  # would not be announced); Undo restores the item and hands focus to it.
  describe "status line + Undo (#1109)" do
    let(:card) { Components::Unpacking::ProgressCard }
    let(:same_live_regions) do
      "window.liveCount === document.getElementById('#{card::COUNT_ID}') && " \
        "window.liveStatus === document.getElementById('#{card::STATUS_ID}')"
    end

    def remember_live_regions
      page.execute_script("window.liveCount = document.getElementById('#{card::COUNT_ID}'); " \
                          "window.liveStatus = document.getElementById('#{card::STATUS_ID}')")
    end

    def count_text(count) = I18n.t("unpacking.remaining_count", count:, total: 4)

    def press_undo
      undo = find("##{card::ID} button", text: /#{I18n.t("unpacking.undo")}/i)
      page.execute_script("arguments[0].focus()", undo)
      undo.send_keys(:enter)
    end

    it "names the unpacked item in the card, in the same live regions" do
      plates, = seeded[:items]
      remember_live_regions
      press_row(plates, :remaining)

      expect(page).to have_css("##{card::STATUS_ID}", text: I18n.t("unpacking.status.unpacked", name: plates.name))
      expect(page).to have_css("##{card::COUNT_ID}", text: count_text(2))
      expect(page.evaluate_script(same_live_regions)).to be(true)
    end

    it "undoes back to the row, clears the line and keeps the live regions" do
      plates, bowls, = seeded[:items]
      press_row(plates, :remaining)
      # Let the tap's own hand-off (to Bowls) finish its render window first.
      expect_focus_in(row_id(bowls, :remaining))
      sleep 0.3
      remember_live_regions
      press_undo

      expect(page).to have_css("##{card::COUNT_ID}", text: count_text(3))
      expect(page).to have_no_css("##{card::ID} button")
      expect(find("##{card::STATUS_ID}", visible: :all).text(:all)).to be_empty
      expect_focus_in(row_id(plates, :remaining))
      expect(page.evaluate_script(same_live_regions)).to be(true)
    end
  end

  # #1035 — the hand-off is captured only for forms inside the checklist, but
  # was consumed by ANY document-level turbo:submit-end. An unrelated Turbo form
  # finishing while the restore is still in flight must not clear it. The
  # restore's fetch is held 600ms (past the render window) and, as soon as it
  # starts, a form outside the surface dispatches the submit-end Turbo would.
  it "keeps the hand-off when an unrelated Turbo form finishes mid-flight" do
    lamp = seeded[:lamp]
    hold_fetches
    page.execute_script(<<~JS)
      const outside = document.createElement("form")
      outside.id = "unrelated-form"
      document.body.appendChild(outside)
      document.addEventListener("turbo:submit-start", (event) => {
        if (event.target === outside) return
        outside.dispatchEvent(new CustomEvent("turbo:submit-end", { bubbles: true, detail: { success: true } }))
      }, { once: true })
    JS
    press_row(lamp, :unpacked)

    expect(page).to have_css("form##{row_id(lamp, :remaining)}")
    expect_focus_in(row_id(lamp, :remaining))
  end

  # #1043 — submit-start wrote the hand-off before deciding to track the form,
  # so a second, untracked form (no submitter id, no declared hand-off) starting
  # inside the checklist mid-restore wiped it. The restore is held 600ms and, as
  # soon as it starts, such a form inside the surface dispatches its submit-start.
  it "keeps the hand-off when an untracked form inside the surface starts mid-flight" do
    lamp = seeded[:lamp]
    hold_fetches
    page.execute_script(<<~JS)
      const surface = document.querySelector("[data-controller~='refocus']")
      const inside = document.createElement("form")
      const button = document.createElement("button")
      inside.appendChild(button)
      surface.appendChild(inside)
      document.addEventListener("turbo:submit-start", (event) => {
        if (event.target === inside) return
        inside.dispatchEvent(new CustomEvent("turbo:submit-start", {
          bubbles: true, detail: { formSubmission: { submitter: button } }
        }))
      }, { once: true })
    JS
    press_row(lamp, :unpacked)

    expect(page).to have_css("form##{row_id(lamp, :remaining)}")
    expect_focus_in(row_id(lamp, :remaining))
  end
end
