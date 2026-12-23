# frozen_string_literal: true

require 'rails_helper'
require 'open3'

RSpec.describe LiveCable::Engine do
  it 'boots in an application without an asset pipeline' do
    script = <<~RUBY
      require 'rails'
      require 'action_controller/railtie'
      require 'action_view/railtie'
      require 'action_cable/engine'
      require 'live_cable'

      class Bare < Rails::Application
        config.eager_load = false
        config.logger = Logger.new($stderr)
        config.secret_key_base = 'bare'
      end

      Bare.initialize!
      print 'booted'
    RUBY

    output, errors, = Dir.mktmpdir do |root|
      Open3.capture3(RbConfig.ruby, '-I', File.expand_path('../../../lib', __dir__), '-e', script, chdir: root)
    end

    expect(output).to eq('booted'), errors
  end
end
