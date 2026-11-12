# frozen_string_literal: true

# Messages sent to each room, as the JSON payloads broadcast for them,
# standing in for a query by room
module RoomHistory
  LOCK = Mutex.new

  class << self
    # @return [void]
    def reset!
      LOCK.synchronize do
        self.rooms = Hash.new { |rooms, room_id| rooms[room_id] = [] }
        self.last_id = 0
      end
    end

    # @param room_id [Integer]
    # @return [Array<Hash{String=>Object}>]
    def for(room_id) = LOCK.synchronize { rooms[room_id].dup }

    # @param room_id [Integer]
    # @param text [String]
    # @return [Hash{String=>Object}] The message
    def add(room_id, text)
      LOCK.synchronize do
        { 'id' => self.last_id += 1, 'text' => text }.tap { |message| rooms[room_id] << message }
      end
    end

    # @param room_id [Integer]
    # @param message [Hash{String=>Object}]
    # @return [void]
    def broadcast(room_id, message) = ActionCable.server.broadcast("lobby_#{room_id}", message)

    private

    # @return [Hash{Integer=>Array<Hash{String=>Object}>}]
    attr_accessor :rooms

    # @return [Integer]
    attr_accessor :last_id
  end

  reset!
end
