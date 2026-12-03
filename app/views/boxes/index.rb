# frozen_string_literal: true

module Views
  module Boxes
    # A2 — Boxes Home. The hub of a Move: a compact progress indicator, a room
    # filter, and the box grid (with a "Start New Box" tile). Renders inside the
    # AppLayout sidebar shell (see AppShellLayout).
    class Index < Views::Base
      include Phlex::Rails::Helpers::FormWith

      # Status chip order (#1008, UX rule 2): what is still to unpack leads —
      # the question at the new home — then packing, with finished boxes last.
      STATUS_ORDER = %w[sealed in_transit unpacking packing unpacked].freeze

      # @rbs move: untyped
      # @rbs boxes: untyped
      # @rbs rooms: untyped
      # @rbs summary: untyped
      # @rbs sort_key: untyped
      # @rbs selected_room_id: untyped
      # @rbs status_counts: Hash[String, Integer]
      # @rbs selected_status: String?
      # @rbs item_counts: untyped
      # @rbs unpack_counts: untyped
      # @rbs editable: untyped
      # @rbs highlight_box_id: untyped
      # @rbs return: void
      def initialize(move:, boxes:, rooms:, summary:, sort_key: Box::DEFAULT_SORT,
                     selected_room_id: nil, status_counts: {}, selected_status: nil,
                     item_counts: {}, unpack_counts: {}, editable: false, highlight_box_id: nil)
        @move = move
        @boxes = boxes
        @rooms = rooms
        @summary = summary
        @sort_key = sort_key
        @selected_room_id = selected_room_id
        @status_counts = status_counts
        @selected_status = selected_status
        @item_counts = item_counts
        @unpack_counts = unpack_counts
        @editable = editable
        @highlight_box_id = highlight_box_id
      end

      #: () -> void
      def view_template
        @boxes.load # one query, reused by the any?/each calls below
        header
        progress_summary
        controls
        @boxes.any? ? grid : empty_state
      end

      private

      #: () -> untyped
      def header
        render Components::Ui::SectionHeader.new(
          eyebrow: I18n.t("moves.status.#{@move.status}", default: @move.status.titleize),
          title: I18n.t("boxes.index.title"),
          subtitle: @move.name
        ) do
          add_button if @editable
        end
      end

      #: () -> untyped
      def add_button
        render Components::Ui::Button.new(
          label: I18n.t("boxes.index.add"),
          icon: Components::Icons::Plus,
          # Carry the room filter so the new box defaults to it (#923).
          href: new_move_box_path(@move, room_id: @selected_room_id)
        )
      end

      # Move-wide progress: packed ratio + pending-review and missing-dimensions
      # counts (Domain §4 progress indicator). Item counts arrive in D5.

      #: () -> untyped
      def progress_summary
        render Components::Ui::Card.new do
          div(class: "flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between") do
            div(class: "w-full sm:max-w-xs") do
              render Components::Ui::ProgressBar.new(
                value: @summary[:sealed], max: [@summary[:total], 1].max,
                label: I18n.t("boxes.summary.packed")
              )
            end
            div(class: "flex gap-section-gap") do
              # Pending review links into the Move-wide review queue (#654) —
              # the count's natural "act on it" destination.
              stat(@summary[:pending_review], I18n.t("boxes.summary.pending_review"),
                   href: move_review_path(@move))
              stat(@summary[:missing_dimensions], I18n.t("boxes.summary.missing_dimensions"))
            end
          end
        end
      end

      # href: makes the stat a link (hover surface) without changing its anatomy.

      #: (untyped value, untyped label, ?href: untyped) -> untyped
      def stat(value, label, href: nil)
        body = proc do
          span(class: "text-headline-md text-text-warm") { value.to_s }
          span(class: "text-label-caps uppercase text-muted") { label }
        end
        if href
          a(href: href, class: "flex flex-col rounded-card px-1 transition hover:bg-surface-container-high", &body)
        else
          div(class: "flex flex-col", &body)
        end
      end

      # Room filter (left) + sort control (right), both GET-param driven so the
      # active room and sort survive each other and stay bookmarkable. `@rooms` is
      # only the rooms holding boxes plus the selected one (#914), so filters show
      # even on an empty filtered result and the user can always switch rooms; the
      # sort control only when there are boxes to sort.
      # `ml-auto` right-aligns the sort without a spacer element. The chip rows
      # use `contain-inline-size` so a long row scrolls in place instead of
      # widening the whole page (its chips no longer set the page's min width).

      #: () -> untyped
      def controls
        return unless @rooms.any? || @boxes.any? || status_chips.any?

        div(class: "flex flex-col gap-3 sm:flex-row sm:items-center") do
          div(class: "flex min-w-0 flex-1 flex-col gap-3") do
            filters if @rooms.any?
            status_filters if status_chips.any?
          end
          div(class: "sm:ml-auto") { sort_control } if @boxes.any?
        end
      end

      #: () -> untyped
      def filters
        div(class: "flex gap-3 overflow-x-auto pb-1 contain-inline-size") do
          chip_link(I18n.t("boxes.filters.all"), boxes_path_with(room_id: nil), @selected_room_id.nil?)
          @rooms.each do |room|
            chip_link(room.name, boxes_path_with(room_id: room.id), @selected_room_id == room.id)
          end
        end
      end

      # Status chips (#1008): the room row's pattern, one chip per status that
      # has boxes in the current room (UX rule 3) plus the selected one, so an
      # active filter stays visible and clearable even when it matches nothing.

      #: () -> untyped
      def status_filters
        div(class: "flex gap-3 overflow-x-auto pb-1 contain-inline-size", role: "group",
            aria: { label: I18n.t("boxes.filters.status_label") }) do
          chip_link(I18n.t("boxes.filters.any_status"), boxes_path_with(status: nil),
                    @selected_status.nil?, kind: :category)
          status_chips.each do |status, count|
            label = I18n.t("boxes.filters.status_count", status: I18n.t("boxes.status.#{status}"),
                                                         count: count)
            chip_link(label, boxes_path_with(status: status), @selected_status == status,
                      kind: :category)
          end
        end
      end

      #: () -> Array[[String, Integer]]
      def status_chips
        @status_chips ||= STATUS_ORDER.filter_map do |status|
          count = @status_counts.fetch(status, 0)
          [status, count] if count.positive? || status == @selected_status
        end
      end

      # Filter links keep the other active filter and the non-default sort, so
      # switching rooms or statuses resets neither — the mirror of the sort
      # control carrying them as hidden fields (#336 review, #1008).

      #: (?room_id: untyped, ?status: String?) -> String
      def boxes_path_with(room_id: @selected_room_id, status: @selected_status)
        query = { room_id: room_id, status: status,
                  sort: (@sort_key unless @sort_key == Box::DEFAULT_SORT) }
        move_boxes_path(@move, query.compact)
      end

      # Auto-submitting GET select (Phlex blocks inline on* handlers, so the
      # submit is driven by the `auto-submit` Stimulus controller — same pattern as
      # Settings labels-per-box). Carries the active room filter through.

      #: () -> untyped
      def sort_control
        form_with(url: move_boxes_path(@move), method: :get,
                  data: { controller: "auto-submit" }) do
          input(type: "hidden", name: "room_id", value: @selected_room_id) if @selected_room_id
          input(type: "hidden", name: "status", value: @selected_status) if @selected_status
          label(class: "flex items-center gap-2 text-label-caps uppercase text-muted") do
            span { I18n.t("boxes.index.sort.label") }
            select(
              name: "sort",
              aria_label: I18n.t("boxes.index.sort.label"),
              data: { action: "change->auto-submit#submit" },
              class: "rounded-full border border-card-border bg-card px-4 py-2 text-body-md " \
                     "normal-case tracking-normal text-text-warm focus:outline-none " \
                     "focus:ring-2 focus:ring-accent-sage/40"
            ) do
              Box::SORTS.each_key do |key|
                option(value: key, selected: key == @sort_key) do
                  I18n.t("boxes.index.sort.#{key}")
                end
              end
            end
          end
        end
      end

      # aria-current marks the active chip for assistive tech (the solid fill is
      # the visual cue). Status chips use the neutral :category tint — sage is
      # reserved for rooms (brand usage law); selected chips fill solid alike.

      #: (untyped label, untyped href, untyped selected, ?kind: Symbol) -> untyped
      def chip_link(label, href, selected, kind: :room)
        a(href: href, class: "flex-shrink-0", aria: { current: ("true" if selected) }) do
          render Components::Ui::Chip.new(label: label, kind: kind, selected: selected)
        end
      end

      # The grid only renders when boxes exist, so the dashed "Start New Box" card
      # would only ever appear alongside existing boxes — redundant with the green
      # "+ Add box" button in the header. Dropped (#260); the empty state (no boxes)
      # keeps its own Add CTA.

      #: () -> untyped
      def grid
        div(class: "grid grid-cols-1 gap-stack-gap sm:grid-cols-2 lg:grid-cols-3") do
          @boxes.each do |box|
            render Components::BoxCard.new(
              box: box, item_count: @item_counts[box.id].to_i,
              unpack_count: @unpack_counts[box.id],
              highlight: box.id == @highlight_box_id,
              duplicatable: @editable
            )
          end
        end
      end

      #: () -> untyped
      def empty_state
        if @selected_room_id || @selected_status
          render Components::Ui::EmptyState.new(
            title: I18n.t("boxes.empty.filtered_title"),
            description: I18n.t("boxes.empty.filtered_description")
          ) do
            render Components::Ui::Button.new(
              label: I18n.t("boxes.filters.clear"),
              # Clears both filters but keeps the non-default sort, like the
              # chip row's clear actions (UX rule 4, #1044).
              href: boxes_path_with(room_id: nil, status: nil),
              variant: :ghost
            )
          end
        else
          render Components::Ui::EmptyState.new(
            title: I18n.t("boxes.empty.title"),
            description: I18n.t("boxes.empty.description")
          ) { add_button if @editable }
        end
      end
    end
  end
end
