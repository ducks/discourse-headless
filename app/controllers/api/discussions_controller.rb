# frozen_string_literal: true

module Api
  class DiscussionsController < JsonApiKit::BaseController
    include ForumApiAccess
    include DiscussionCreation

    resource :discussions

    def create
      attributes = creation_attributes(title: String, raw: String, category_id: Integer)
      category = Category.find_by(id: attributes.delete(:category_id))
      raise Discourse::NotFound unless category && guardian.can_see?(category)
      raise Discourse::InvalidAccess unless guardian.can_create?(Topic, category)
      publish_post(attributes.merge(category: category.id)) { |post| post.topic }
    end

    def show
      # Events published while the query runs must be replayable.
      position = MessageBus.last_id("/topic/#{params[:id].to_i}")
      document =
        JsonApiKit::Document::Individual.for(
          params[:id],
          request.query_parameters,
          resource:,
          client:,
        )
      if document.is_a?(JsonApiKit::Document::Individual)
        document.to_h[:meta] = { messageBusLastId: position }
      end
      render_document(document)
    end
  end
end
