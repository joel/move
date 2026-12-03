# frozen_string_literal: true

# The Boxes home's GET filters (BoxesController): room (#914/#923), status
# (#1008) and sort (#336). Each resolves its param against a whitelist — the
# Move's own rooms, Box::STATUSES, Box::SORTS — so an unknown or malformed
# value is a cleared filter (or the default sort), never a stray query.
# Expects the including controller to set @move (MoveScopedController pattern).
# NB: concern modules are unchecked by Steep (Steepfile note); this module's
# surface is declared in sig/concerns.rbs like the other controller concerns.
module BoxListFilters
  extend ActiveSupport::Concern

  private

  # The `?room_id=` filter resolved through the Move's own rooms. Shared by
  # index, new and create (#923). Memoised, including a nil result.
  def filter_room
    return @filter_room if defined?(@filter_room)

    @filter_room = (@move.rooms.find_by(id: params[:room_id]) if params[:room_id].present?)
  end

  # The `?status=` filter (#1008): a Box::STATUSES member, or nil.
  def filter_status
    Box::STATUSES.find { |status| status == params[:status] }
  end

  # Permitted `?sort=` key for the Boxes list; defaults to "recent" (newest
  # first) so a freshly added box lands at the top (#336).
  def sort_key
    @sort_key ||= Box::SORTS.key?(params[:sort]) ? params[:sort] : Box::DEFAULT_SORT
  end
end
