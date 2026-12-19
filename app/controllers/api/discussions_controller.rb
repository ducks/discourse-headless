# frozen_string_literal: true

module Api
  class DiscussionsController < JsonApiKit::BaseController
    include ForumApiAccess

    resource :discussions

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
