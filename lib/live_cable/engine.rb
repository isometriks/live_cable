# frozen_string_literal: true

module LiveCable
  class Engine < ::Rails::Engine
    config.before_configuration do |app|
      # Setup autoloader to use Live namespace for components
      live_component_dir = app.root.join('app/live')

      if live_component_dir.directory?
        Rails.autoloaders.main.push_dir(live_component_dir, namespace: Live)
      else
        LiveCable.warn_once(
          "[LiveCable] #{live_component_dir} does not exist, so no components are autoloaded. Create it, then restart."
        )
      end

      # Add LiveCable to importmap (skip when using jsbundling/npm)
      if app.config.respond_to?(:importmap)
        app.config.importmap.paths << root.join('config/importmap.rb')
      end
    end

    initializer 'live_cable.assets_precompile' do |app|
      # An application that bundles the npm package may have no asset pipeline
      app.config.assets.precompile << %w[live_cable/**/*.js] if app.config.respond_to?(:assets)
    end

    initializer 'live_cable.renderer' do |_app|
      ActionView::Template.register_template_handler(:'live.erb', Rendering::Handler)
      # RubyTracker reads compiled Ruby, where a .live.erb template's renders are strings or inlined
      require 'action_view/dependency_tracker'
      ActionView::DependencyTracker.register_tracker(:'live.erb', ActionView::DependencyTracker::ERBTracker)
    end

    initializer 'live_cable.action_cable' do
      ActiveSupport.on_load(:action_cable_connection) do
        prepend LiveCable::ActionCableConnection
      end
    end

    initializer 'live_cable.active_record' do
      ActiveSupport.on_load :active_record do
        include ModelObserver

        ActiveRecord::PredicateBuilder.prepend(PredicateBuilder)
        Arel::Predications.prepend(ArelPredications)
        ActiveRecord::FinderMethods.prepend(RecordIds::FinderMethods)
        # Rails 7.1's Relation has no destroy of its own; giving it one breaks association destroy
        ActiveRecord::Relation.prepend(RecordIds::Relation) if ActiveRecord::Relation.method_defined?(:destroy)
        ActiveRecord::Core::ClassMethods.prepend(RecordIds::CoreClassMethods)
        ActiveRecord::Associations::CollectionAssociation.prepend(RecordIds::CollectionAssociation)
        ActiveRecord::Persistence::ClassMethods.prepend(RecordIds::PersistenceClassMethods)
        ActiveRecord::Associations::SingularAssociation.prepend(AssociationRecords::SingularAssociation)
        ActiveRecord::Associations::CollectionAssociation.prepend(AssociationRecords::CollectionAssociation)
      end
    end
  end
end
