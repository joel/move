require "rails_helper"

RSpec.describe "Searches" do
  let(:user) { create(:user) }
  let(:move) { create(:move, created_by: user) }

  before do
    stub_current_user(user)
    stub_current_tenant("acme")
  end

  # Indexing is event-driven off the item actions; factory-built items don't emit
  # those events, so index them explicitly for these controller-level specs.
  def index_all
    move.items.includes(box: :room).find_each { |i| Search::RefreshDocument.new.call(item: i) }
  end

  describe "GET /moves/:move_id/search" do
    it "does not 500 on a query containing a NUL byte (#1101)" do
      box = create(:box, move:, number: "5")
      create(:item, :confirmed, move:, box:, name: "Desk lamp")
      index_all

      get "#{move_search_path(move)}?q=la%00mp"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Desk lamp")
    end

    it "does not 500 on the reported trailing-NUL URL (#1101)" do
      box = create(:box, move:, number: "5")
      create(:item, :confirmed, move:, box:, name: "Desk lamp")
      index_all

      get "#{move_search_path(move)}?q=lamp%00"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Desk lamp")
    end

    it "shows the no-results state for an interior-NUL query with no matches (#1101)" do
      create(:room, move:, name: "Kitchen")

      get "#{move_search_path(move)}?q=zz%00qq"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("searches.empty.description"))
      expect(response.body).not_to include("\u0000")
    end

    it "shows the no-results state for a NUL-only query (#1101)" do
      get "#{move_search_path(move)}?q=%00%00"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("searches.hint"))
    end

    it "renders the search hero + example hints with no query" do
      get move_search_path(move)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("searches.hint"))
      expect(response.body).to include("kitchen electronics")
    end

    it "returns matching items with box + room context" do
      room = create(:room, move:, name: "Kitchen")
      box = create(:box, move:, number: "1", room:)
      create(:item, :confirmed, move:, box:, name: "Cast iron skillet")
      index_all

      get move_search_path(move, q: "skillet")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Cast iron skillet").and include("Box 001").and include("Kitchen")
    end

    it "renders the item's photo thumbnail on the result card" do
      box = create(:box, move:, number: "3")
      media = create(:media, move:, box:)
      create(:item, :confirmed, move:, box:, source_media: media, name: "Copper kettle")
      index_all

      get move_search_path(move, q: "kettle")

      expect(response).to have_http_status(:ok)
      aggregate_failures do
        expect(response.body).to include('alt="Copper kettle"')
        expect(response.body).to include('loading="eager"')
      end
    end

    it "renders the placeholder tile, not an image, for a photo-less item" do
      box = create(:box, move:, number: "4")
      create(:item, :confirmed, move:, box:, name: "Bare lamp")
      index_all

      get move_search_path(move, q: "lamp")

      expect(response.body).to include("Bare lamp")
      expect(response.body).not_to include("<img")
    end

    it "eager-loads the first row of thumbnails, lazy-loads the rest" do
      box = create(:box, move:, number: "5")
      4.times do |i|
        media = create(:media, move:, box:)
        create(:item, :confirmed, move:, box:, source_media: media, name: "Mug #{i}")
      end
      index_all

      get move_search_path(move, q: "mug")

      aggregate_failures do
        expect(response.body.scan('loading="eager"').size).to eq(3)
        expect(response.body.scan('loading="lazy"').size).to eq(1)
      end
    end

    it "overlays a more-like-this shortcut on each result card without nesting anchors (#724)" do
      box = create(:box, move:, number: "3")
      create(:item, :confirmed, move:, box:, name: "Power strip")
      index_all

      get move_search_path(move, q: "strip")

      aggregate_failures do
        expect(response.body).to include(move_search_path(move, q: "Power strip"))
        expect(response.body).to include(I18n.t("searches.more_like_this", name: "Power strip"))
        expect(Capybara.string(response.body)).to have_no_css("a a")
      end
    end

    # #915: on a phone, refocusing the input after a search reopens the soft
    # keyboard over the results the user just asked for (ux rule 5).
    describe "query input focus and label (#915)" do
      def query_input
        Capybara.string(response.body).find_field("q")
      end

      it "autofocuses the labelled query input on the empty page" do
        get move_search_path(move)

        aggregate_failures do
          expect(query_input[:autofocus]).not_to be_nil
          expect(query_input[:"aria-label"]).to eq(I18n.t("searches.input_label"))
        end
      end

      it "does not autofocus the input when showing results, keeping the query" do
        create(:item, :confirmed, move:, box: create(:box, move:, number: "6"), name: "Desk lamp")
        index_all

        get move_search_path(move, q: "lamp")

        aggregate_failures do
          expect(response.body).to include("Desk lamp")
          expect(query_input[:autofocus]).to be_nil
          expect(query_input[:value]).to eq("lamp")
          expect(query_input[:"aria-label"]).to eq(I18n.t("searches.input_label"))
        end
      end

      it "does not autofocus the input on the no-results page" do
        get move_search_path(move, q: "zzzznotathing")

        expect(query_input[:autofocus]).to be_nil
      end
    end

    it "shows the no-results state for an unmatched query" do
      get move_search_path(move, q: "zzzznotathing")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("searches.empty.description"))
    end

    it "excludes needs_correction items from results" do
      box = create(:box, move:, number: "2")
      create(:item, move:, box:, name: "Hidden lamp", review_state: "needs_correction")
      index_all

      get move_search_path(move, q: "lamp")

      expect(response.body).not_to include("Hidden lamp")
    end

    # #1006 — a fresh capture is findable before review, marked as unreviewed.
    it "includes pending_review items, marked Unreviewed; confirmed items carry no mark" do
      box = create(:box, move:, number: "5")
      create(:item, move:, box:, name: "Electric kettle", review_state: "pending_review")
      create(:item, :confirmed, move:, box:, name: "Kettle descaler")
      index_all

      get move_search_path(move, q: "kettle")

      page = response.parsed_body
      card = ->(name) { page.css("h3").find { |h| h.text.strip == name }.ancestors("a").first }
      expect(card.call("Electric kettle").text).to include(I18n.t("searches.unreviewed"))
      expect(card.call("Kettle descaler").text).not_to include(I18n.t("searches.unreviewed"))
    end

    it "surfaces recent successful searches on the empty state, replacing examples" do
      room = create(:room, move:, name: "Kitchen")
      box = create(:box, move:, number: "1", room:)
      create(:item, :confirmed, move:, box:, name: "Cast iron skillet")
      index_all

      get move_search_path(move, q: "skillet")
      get move_search_path(move)

      expect(response.body).to include(I18n.t("searches.recent"))
      expect(response.body).to include("“skillet”")
      expect(response.body).not_to include("kitchen electronics")
    end

    it "does not remember a search that found nothing" do
      get move_search_path(move, q: "zzzznotathing")
      get move_search_path(move)

      expect(response.body).not_to include(I18n.t("searches.recent"))
      expect(response.body).to include("kitchen electronics")
    end

    # #922: a search that finds nothing keeps a way forward under the empty state.
    describe "no-results suggestions (#922)" do
      def chip_texts
        Capybara.string(response.body).all("a[href*='/search?q=']").map(&:text)
      end

      before do
        kitchen = create(:room, move:, name: "Kitchen")
        create(:item, :confirmed, move:, box: create(:box, move:, number: "1", room: kitchen),
                                  name: "Cast iron skillet")
        index_all
      end

      it "offers the user's recent searches as chips" do
        get move_search_path(move, q: "skillet")
        get move_search_path(move, q: "zzzznotathing")

        aggregate_failures do
          expect(response.body).to include(I18n.t("searches.empty.description"))
          expect(response.body).to include(I18n.t("searches.recent"))
          expect(chip_texts).to eq(["“skillet”"])
          expect(response.body).to include(move_search_path(move, q: "skillet"))
        end
      end

      it "offers examples from the move's own rooms and items when there are no recent searches" do
        get move_search_path(move, q: "zzzznotathing")

        aggregate_failures do
          expect(response.body).to include(I18n.t("searches.empty.description"))
          expect(response.body).not_to include(I18n.t("searches.recent"))
          expect(chip_texts).to eq(["“Kitchen”", "“Cast iron skillet”"])
          expect(response.body).not_to include("kitchen electronics")
        end
      end

      it "falls back to the static examples for a move with no searchable items" do
        get move_search_path(create(:move, created_by: user), q: "zzzznotathing")

        expect(response.body).to include("kitchen electronics")
      end

      it "leaves the failed query out of the suggestions" do
        get move_search_path(move, q: "skillet")
        Item.find_by!(name: "Cast iron skillet").update!(review_state: "needs_correction")
        index_all

        get move_search_path(move, q: "SKILLET")

        aggregate_failures do
          expect(response.body).to include(I18n.t("searches.empty.title", query: "SKILLET"))
          expect(chip_texts.map(&:downcase)).not_to include("“skillet”")
          expect(response.body).not_to include(I18n.t("searches.recent"))
        end
      end
    end

    it "links the sidebar Search destination to this move" do
      get move_boxes_path(move)

      expect(response.body).to include(move_search_path(move))
    end
  end
end
