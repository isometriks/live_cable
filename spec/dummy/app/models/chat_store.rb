# frozen_string_literal: true

# Chat messages kept in memory, standing in for a model whose after_commit
# callbacks broadcast { event:, id: } to the chat's subscribers
class ChatStore
  CHANNEL = 'chat'
  LOCK = Mutex.new

  Message = Data.define(:id, :author, :body, :likes)

  class << self
    # @return [void]
    def reset!
      LOCK.synchronize do
        self.messages = {}
        self.last_id = 0
      end
    end

    # @return [Array<Message>]
    def all = LOCK.synchronize { messages.values }

    # @param id [Integer, String]
    # @return [Message, nil]
    def find(id) = LOCK.synchronize { messages[id.to_i] }

    # @param body [String]
    # @param author [String]
    # @param publish [Boolean] Whether subscribers hear of it
    # @return [Message]
    def add(body, author: 'Ann', publish: true)
      message = LOCK.synchronize do
        self.last_id += 1
        messages[last_id] = Message.new(id: last_id, author:, body:, likes: 0)
      end

      publish('created', message.id) if publish
      message
    end

    # @param id [Integer, String]
    # @return [Message, nil]
    def like(id)
      message = LOCK.synchronize do
        messages[id.to_i] &&= messages[id.to_i].with(likes: messages[id.to_i].likes + 1)
      end

      publish('updated', message.id) if message
      message
    end

    # @param id [Integer, String]
    # @param publish [Boolean] Whether subscribers hear of it
    # @return [void]
    def delete(id, publish: true)
      publish('deleted', id.to_i) if LOCK.synchronize { messages.delete(id.to_i) } && publish
    end

    # @param event [String] created, updated or deleted
    # @param id [Integer]
    # @return [void]
    def publish(event, id) = ActionCable.server.broadcast(CHANNEL, { event:, id: })

    private

    # @return [Hash{Integer=>Message}]
    attr_accessor :messages

    # @return [Integer]
    attr_accessor :last_id
  end

  reset!
end
