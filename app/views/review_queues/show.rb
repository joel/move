# frozen_string_literal: true

module Views
  module ReviewQueues
    # Move-wide review queue (#654) — every photo still holding an unreviewed
    # co-located item, newest first (#687), plus a "Review all" entry into the
    # cross-box walk. Sibling of the Gallery (shared ViewToggle); renders inside
    # the AppLayout sidebar shell.
    class Show < Views::Base
      # @rbs move: untyped
      # @rbs media: untyped
      # @rbs pending_counts: untyped
      # @rbs over_cap: untyped
      # @rbs had_reviewable: untyped
      # @rbs leftover_unreviewed: untyped
      # @rbs leftover_item: untyped
      # @rbs editable: bool
      # @rbs return: void
      def initialize(move:, media:, pending_counts:, over_cap: false, had_reviewable: false,
                     leftover_unreviewed: 0, leftover_item: nil, editable: true)
        @move = move
        @media = media
        @pending_counts = pending_counts
        @over_cap = over_cap
        @had_reviewable = had_reviewable
        # Unreviewed items with no walkable photo (resolved on the item page) —
        # keeps the caught-up copy honest while the entry badges count them.
        @leftover_unreviewed = leftover_unreviewed
        # The oldest of those, opened by the caught-up state's primary action
        # (#1077); a viewer or archived Move gets a neutral "view" (#1072).
        @leftover_item = leftover_item
        @editable = editable
      end

      #: () -> void
      def view_template
        div(class: "flex flex-col gap-section-gap") do
          header
          render Components::Gallery::ViewToggle.new(move: @move, active: "review")
          cap_notice if @over_cap
          if @media.any?
            review_all
            grid
          else
            empty_state
          end
        end
      end

      private

      #: () -> untyped
      def header
        render Components::Ui::SectionHeader.new(
          eyebrow: @move.name,
          title: I18n.t("review_queues.show.title"),
          subtitle: I18n.t("review_queues.show.subtitle")
        )
      end

      #: () -> untyped
      def cap_notice
        p(class: "text-body-md text-on-surface-variant") do
          I18n.t("review_queues.show.capped", count: ReviewQueuesController::CAP)
        end
      end

      # Entry into the cross-box walk: the newest pending photo (#687), in
      # queue mode.

      #: () -> untyped
      def review_all
        div do
          first = @media.fetch(0)
          a(
            href: move_box_review_photo_path(@move, first.box, first, queue: "move"),
            class: "inline-flex items-center justify-center gap-2 rounded-full bg-accent-sage " \
                   "px-6 py-3 text-sm font-bold text-page transition hover:opacity-90 active:scale-[0.98]"
          ) do
            plain I18n.t("review_queues.show.review_all")
            render Components::Icons::ChevronRight.new(css: "h-4 w-4")
          end
        end
      end

      #: () -> untyped
      def grid
        render Components::ReviewQueue::Grid.new(
          move: @move, media: @media, pending_counts: @pending_counts
        )
      end

      # Caught-up (the Move has review-walkable photos, none pending) vs
      # never-had-photos — a queue that empties by being worked deserves a
      # different message than one that never filled. Leftover pending items
      # win over the photo-history branch: even a Move with NO reviewable
      # photo must not say "nothing to review" while the entry badges count
      # photo-less pending items (Codex review, PR #655).

      #: () -> untyped
      def empty_state
        if @had_reviewable || @leftover_unreviewed.to_i.positive?
          render Components::Ui::EmptyState.new(
            icon: Components::Icons::Check,
            title: I18n.t("review_queues.show.empty.caught_up_title"),
            description: caught_up_description
          ) do
            leftover_action if @leftover_item
            render Components::Ui::Button.new(
              label: I18n.t("review_queues.show.empty.browse_gallery"),
              href: move_gallery_path(@move),
              variant: :ghost
            )
          end
        else
          render Components::Ui::EmptyState.new(
            icon: Components::Icons::Camera,
            title: I18n.t("review_queues.show.empty.title"),
            description: I18n.t("review_queues.show.empty.description")
          )
        end
      end

      # The forward path out of a caught-up queue that still counts loose items
      # (#1077, UX rule 1): open the oldest on its item page. Only an editor of
      # a writable Move is invited to review it; others just view it (#1072).
      # The editor's link is tagged `from=review_queue` (#1082) so the item page
      # offers a Next step back through the queue once the item is confirmed.

      #: () -> untyped
      def leftover_action
        key = @editable ? "review_leftover" : "view_leftover"
        render Components::Ui::Button.new(
          label: I18n.t("review_queues.show.empty.#{key}"),
          href: move_item_path(@move, @leftover_item, **leftover_origin)
        )
      end

      #: () -> Hash[Symbol, String]
      def leftover_origin
        @editable ? { from: Components::Items::BackLink::REVIEW_QUEUE } : {}
      end

      # "Every detected item has been reviewed" would lie while photo-less /
      # moved-away pending items still count in the entry badges — those are
      # resolved from their item pages (#146), so say so.

      #: () -> String
      def caught_up_description
        if @leftover_unreviewed.to_i.positive?
          key = @editable ? "caught_up_leftover" : "caught_up_leftover_read_only"
          I18n.t("review_queues.show.empty.#{key}", count: @leftover_unreviewed)
        else
          I18n.t("review_queues.show.empty.caught_up_description")
        end
      end
    end
  end
end
