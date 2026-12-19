# frozen_string_literal: true

module DiscussionCreation
  extend ActiveSupport::Concern

  included { before_action :require_forum_user, only: :create }

  private

  def require_forum_user
    raise Discourse::InvalidAccess unless current_user
  end

  def creation_attributes(**types)
    unless request.media_type == JsonApiKit::MediaType::JSON_API
      raise JsonApiKit::UnsupportedMediaType, "Send application/vnd.api+json."
    end

    attributes = request_body.parameters
    duration = attributes[:typing_duration_msecs]
    if !duration.nil? && (!duration.is_a?(Integer) || duration.negative?)
      raise JsonApiKit::BadRequest, "Invalid typingDurationMsecs."
    end

    if (attributes.keys - types.keys - [:typing_duration_msecs]).any?
      raise JsonApiKit::BadRequest, "Unsupported attributes for this resource."
    end

    types.each do |name, type|
      value = attributes[name]
      next if name == :reply_to_post_number && value.nil?
      if !value.is_a?(type) || (type == Integer && !value.positive?)
        raise JsonApiKit::BadRequest, "Missing or invalid #{name.to_s.camelize(:lower)}."
      end
    end
    attributes
  end

  def publish_post(attributes)
    user =
      DiscoursePluginRegistry.apply_modifier(
        :posts_controller_create_user,
        current_user,
        attributes,
      )
    result =
      NewPostManager.new(
        user,
        attributes.merge(first_post_checks: !is_api?, advance_draft: !is_api?),
      ).perform

    if result.failed?
      render_write_error(result)
    elsif !result.post
      render json: {
               meta: {
                 action: result.action,
               },
             },
             status: :accepted,
             content_type: JsonApiKit::Pagination::Profile::MEDIA_TYPE
    else
      render_document(yield(result.post), status: :created)
    end
  end

  def render_write_error(result)
    raise Discourse::NotFound if result.not_found
    raise Discourse::InvalidAccess if result.forbidden
    raise JsonApiKit::BadRequest if result.errors.empty?
    render_validation_errors(result.errors)
  end
end
