# frozen_string_literal: true

module Views
  module Items
    # C3 — Item detail / edit. Two-column on desktop: source media (full image,
    # never cropped) on the left; the edit form plus Move and Remove/Restore
    # controls on the right. Review and presence are shown as independent axes.
    class Show < Views::Base
      # The "Confirm item" button (#375); items#update streams remove it.
      CONFIRM_ID = "item-confirm"

      #: (move: untyped, item: untyped, boxes: untyped, ?editable: untyped, ?photo_siblings: untyped, ?find_list_pinned: bool, ?origin: untyped) -> void
      def initialize(move:, item:, boxes:, editable: false, photo_siblings: 0, find_list_pinned: false,
                     origin: {})
        @move = move
        # The page the item was opened from (#960), as allow-listed params from
        # Components::Items::BackLink.origin_params; the forms carry it on.
        @origin = origin
        @item = item
        @boxes = boxes
        @editable = editable
        # Count of *other* in-box items detected in this item's source photo (0 for
        # manual items) — surfaces the one-photo → many-items relationship on C3.
        @photo_siblings = photo_siblings
        @find_list_pinned = find_list_pinned
      end

      #: () -> void
      def view_template
        back_link
        header
        div(class: "grid grid-cols-1 gap-stack-gap lg:grid-cols-12") do
          media_panel
          edit_panel
        end
        # The cross-box family (#642) — a stable Turbo target that presence
        # changes replace, empty when the item is in no live group.
        render Components::Items::GroupRail.new(move: @move, item: @item)
      end

      private

      #: () -> untyped
      def back_link
        render Components::Items::BackLink.new(move: @move, item: @item, origin: @origin)
      end

      #: () -> untyped
      def header
        render Components::Ui::SectionHeader.new(
          eyebrow: box_context(@item.box), title: I18n.t("items.show.title")
        ) do
          # Inline auto-save indicator (C3 has no Save button); replaced by the
          # items#update Turbo Stream after each field change.
          render Components::Ui::SaveStatus.new if @editable
        end
      end

      # --- Left: source media ------------------------------------------------

      #: () -> untyped
      def media_panel
        section(class: "lg:col-span-5") do
          div(class: "relative overflow-hidden rounded-card border border-card-border bg-surface-container-high") do
            state_badges
            media_image
            box_caption
          end
          sibling_note
        end
      end

      # "Detected with N other items in this photo" — only when this item came from
      # a photo that yielded more than one in-box item.

      #: () -> untyped
      def sibling_note
        return unless @photo_siblings.positive?

        p(class: "mt-3 text-body-md text-muted") do
          I18n.t("items.show.from_same_photo", count: @photo_siblings)
        end
      end

      #: () -> untyped
      def media_image
        if @item.source_media&.image_displayable?
          # The page's LCP element — eager + high priority, never lazy (#673).
          render Components::Ui::BlurUpImage.new(
            src: MediaVariants::TransformUrl.for(@item.source_media, :detail),
            lqip: @item.source_media.image_lqip,
            img_class: "aspect-square w-full object-cover",
            fetchpriority: "high", decoding: "async"
          )
        elsif @item.source_media&.image_unavailable?
          unavailable_placeholder
        else
          div(class: "flex aspect-square w-full items-center justify-center text-muted") do
            render Components::Icons::Camera.new(css: "h-10 w-10")
          end
        end
      end

      # Master blob unrecoverable (#563) — the item data is intact, only the photo
      # is gone.

      #: () -> untyped
      def unavailable_placeholder
        div(class: "flex aspect-square w-full flex-col items-center justify-center gap-2 text-muted") do
          render Components::Icons::ImageOff.new(css: "h-10 w-10")
          span(class: "text-body-md") { I18n.t("ui.media.unavailable") }
        end
      end

      #: () -> untyped
      def state_badges
        render Components::Items::StateBadges.new(item: @item)
      end

      #: () -> untyped
      def box_caption
        div(class: "absolute inset-x-0 bottom-0 bg-gradient-to-t from-black/60 to-transparent p-3") do
          span(class: "text-label-caps uppercase text-white") { box_context(@item.box) }
        end
      end

      # --- Right: edit + move + remove --------------------------------------

      #: () -> untyped
      def edit_panel
        section(class: "lg:col-span-7") do
          render Components::Ui::Card.new(padding: "p-6") do
            @editable ? editable_body : read_only_body
            search_similar_action
          end
        end
      end

      # Seeded search by this item's name (#724) — the looser companion to the
      # precomputed GroupRail below — plus the personal find-list toggle (#730).
      # Both are read-only-safe, so the row renders in editable and
      # viewer/archived modes alike (pinning mutates only personal rows).

      #: () -> untyped
      def search_similar_action
        div(class: "mt-5 flex flex-wrap items-center gap-3 border-t border-card-border pt-4",
            data: { controller: "refocus" }) do
          render Components::Ui::Button.new(
            label: I18n.t("items.show.search_similar"),
            href: move_search_path(@move, q: @item.name),
            variant: :ghost,
            icon: Components::Icons::Search
          )
          render Components::FindLists::Toggle.new(
            move: @move, item: @item, pinned: @find_list_pinned, variant: :labeled
          )
        end
      end

      #: () -> untyped
      def editable_body
        render Components::ItemForm.new(
          models: [@move, @item], item: @item, autosave: true, url: move_item_path(@move, @item, **@origin)
        )
        confirm_control
        review_next
        render Components::Items::PresenceControls.new(
          move: @move, item: @item, boxes: @boxes, editable: @editable, origin: @origin
        )
      end

      # Confirm a pending in-box item as is (#375). The autosaving name field
      # only confirms on a change, and an item no box photo backs can't be
      # confirmed from the review walk, so this is its "looks right" action.
      # It submits the autosave form itself (the `form` attribute), so it sends
      # the live name, never a stale copy, through items#update: the same
      # authoritative edit (Items::Update) a rename makes. Every update stream
      # removes this button (any save confirms the item).

      #: () -> untyped
      def confirm_control
        return if @item.removed? || %w[pending_review needs_correction].exclude?(@item.review_state)

        div(class: "mt-4") do
          button(type: "submit", id: CONFIRM_ID, form: Components::ItemForm::AUTOSAVE_ID,
                 class: Components::Ui::Button.classes(variant: :secondary)) { I18n.t("items.show.confirm") }
        end
      end

      # The review walk's Next step (#1078), on a visit from a box's review entry
      # or the Move-wide review queue (#1082).

      #: () -> untyped
      def review_next
        return unless Components::Items::ReviewNext.applies?(@origin, @editable)

        render Components::Items::ReviewNext.new(move: @move, item: @item, origin: @origin)
      end

      # Read-only detail for viewers / archived Moves: the item name, rendered as
      # labelled text instead of an input.

      #: () -> untyped
      def read_only_body
        div(class: "flex flex-col gap-5") do
          detail_row(I18n.t("items.form.name"), @item.name)
          p(class: "border-t border-card-border pt-4 text-body-md text-muted") do
            I18n.t(@move.archived? ? "items.show.archived" : "items.show.view_only")
          end
        end
      end

      #: (untyped label, untyped value) -> untyped
      def detail_row(label, value)
        div(class: "flex flex-col gap-1") do
          span(class: "text-label-caps uppercase text-muted") { label }
          span(class: "text-body-lg text-text-warm") { value }
        end
      end

      #: (untyped box) -> String
      def box_context(box)
        number = box.padded_number
        room = box.room&.name
        room ? "#{I18n.t("items.box", number:)} · #{room}" : I18n.t("items.box", number:)
      end
    end
  end
end
