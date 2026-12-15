# frozen_string_literal: true

module Components
  module Items
    # C3 — the right-column footer controls: Move (to another box) and the
    # presence action (Restore / Mark-unpacked / Delete), whose meaning flips with
    # the item's presence and the box's lifecycle phase. Stable id so
    # items#mark_removed / #restore can Turbo-replace it after a presence change —
    # Move hides while removed, and the presence button swaps — with no reload.
    class PresenceControls < Components::Base
      include Phlex::Rails::Helpers::ButtonTo
      include Phlex::Rails::Helpers::FormWith

      ID = "item-presence-controls"

      #: (move: untyped, item: untyped, boxes: untyped, editable: untyped, ?origin: Hash[Symbol, String]) -> void
      def initialize(move:, item:, boxes:, editable:, origin: {})
        @move = move
        @item = item
        @boxes = boxes
        @editable = editable
        # The allow-listed back-link origin (#960), carried on each form's URL
        # so the redirect back to the item keeps it.
        @origin = origin
      end

      #: () -> void
      def view_template
        div(id: ID, class: "mt-2 flex flex-wrap items-center gap-3 border-t border-card-border pt-5") do
          if @editable
            move_control
            presence_control
          end
        end
      end

      private

      #: () -> untyped
      def move_control
        # A removed item must be restored before it can be moved — hide Move while
        # removed (the footer shows Restore instead).
        return if @item.removed?

        others = @boxes.reject { |b| b.id == @item.box_id }
        open, unpacked = others.partition { |b| !b.unpacked? }
        # Every other box is unpacked: Items::Move would refuse them all (#839).
        return if open.empty?

        # Box.distinct_padded_labels keeps "1"/"01" distinguishable (#1076) —
        # built from the already-loaded boxes, so no extra query.
        @labels = Box.distinct_padded_labels(others.map { |b| [b.id, b.number] })

        form_with(url: move_move_item_path(@move, @item, **@origin), method: :patch,
                  class: "flex items-center gap-2") do
          select(
            name: "target_box_id",
            class: "rounded-card border border-card-border bg-card px-3 py-2 text-text-warm"
          ) { move_options(open, unpacked) }
          button(type: "submit", class: ghost_button) { I18n.t("items.show.move") }
        end
      end

      #: (Array[untyped] open, Array[untyped] unpacked) -> void
      def move_options(open, unpacked)
        open.each { |b| option(value: b.id) { box_context(b) } }
        unpacked_options(unpacked)
      end

      # The remove control's meaning depends on where the box is in its lifecycle.
      # A *removed* item offers Restore-to-box — its only C3 undo — except on a
      # completed (`unpacked`) box, where restoring would contradict the terminal
      # state (Items::RestoreToBox refuses it): there the control is a link to
      # the unpacking surface, whose Undo reopens the box (#756 Codex).
      # Otherwise: while unpacking/unpacked, removing means "physically taken
      # out" (presence → removed, reversible); while *packing*, the item was
      # added by mistake — Delete it. A sealed / in-transit box is closed: no
      # removal control — unseal it to edit contents.

      #: () -> untyped
      def presence_control
        if @item.removed?
          @item.box.unpacked? ? reopen_to_restore_link : restore_to_box_control
        elsif @item.box.unpacking? || @item.box.unpacked?
          mark_unpacked_control
        elsif @item.box.packing?
          delete_control
        end
      end

      #: () -> untyped
      def restore_to_box_control
        button_to(
          I18n.t("items.show.restore"), restore_move_item_path(@move, @item, **@origin),
          method: :patch, class: ghost_button
        )
      end

      #: () -> untyped
      def reopen_to_restore_link
        a(href: view_context.move_box_unpacking_path(@move, @item.box), class: ghost_button) do
          plain I18n.t("items.show.reopen_to_restore")
        end
      end

      #: () -> untyped
      def mark_unpacked_control
        button_to(
          I18n.t("items.show.mark_unpacked"), mark_removed_move_item_path(@move, @item, **@origin),
          method: :patch, class: danger_button,
          data: { turbo_confirm: I18n.t("items.show.mark_unpacked_confirm") }
        )
      end

      #: () -> untyped
      def delete_control
        button_to(
          I18n.t("items.show.delete"), move_item_path(@move, @item, **@origin),
          method: :delete, class: danger_button,
          data: { turbo_confirm: I18n.t("items.show.delete_confirm") }
        )
      end

      #: () -> untyped
      def ghost_button
        "inline-flex items-center justify-center gap-2 rounded-full px-5 py-2 text-sm " \
          "font-bold text-text-warm transition hover:bg-surface-container-high active:scale-[0.98]"
      end

      # Destructive action — filled error red (mirrors Ui::Button :danger variant).

      #: () -> untyped
      def danger_button
        "inline-flex items-center justify-center gap-2 rounded-full px-5 py-2 text-sm " \
          "font-bold bg-error text-on-error transition hover:opacity-90 active:scale-[0.98]"
      end

      # Unpacked boxes stay listed (a picker is a selection surface) but are
      # disabled and sorted last, so the user sees why their box isn't
      # choosable: Items::Move refuses them (#839). Reopening the box enables it.

      #: (Array[untyped] boxes) -> void
      def unpacked_options(boxes)
        boxes.each do |b|
          option(value: b.id, disabled: true) do
            I18n.t("items.show.move_target_unpacked", box: box_context(b))
          end
        end
      end

      #: (untyped box) -> untyped
      def box_context(box)
        number = @labels.fetch(box.id)
        room = box.room&.name
        room ? "#{I18n.t("items.box", number:)} · #{room}" : I18n.t("items.box", number:)
      end
    end
  end
end
