# frozen_string_literal: true

class IqdbClientPolicy < ApplicationPolicy
  # Fork: a search by uploaded file reads and decodes the upload inside the web request, so it draws from its own,
  # smaller bucket. Searches by post, asset, hash or address keep the shared one.
  def rate_limit_for_show(request:)
    search = request.params[:search]

    if search.respond_to?(:key?) && search[:file].present?
      { action: "iqdb_queries:file", rate: 1.0 / 10.seconds, burst: 3 }
    else
      { rate: 1.0 / 1.second, burst: 20 }
    end
  end
  alias_method :rate_limit_for_create, :rate_limit_for_show
end
