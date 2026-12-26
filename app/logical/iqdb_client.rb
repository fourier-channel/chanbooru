# frozen_string_literal: true

# An API client for Danbooru's internal IQDB instance. Can add images, remove
# images, and search for images in IQDB.
#
# @see https://github.com/danbooru/iqdb
class IqdbClient
  class Error < StandardError; end

  # Fork: a search by file is read and decoded inside the web request, so it is capped well below the upload limit.
  MAX_QUERY_FILE_SIZE = 10.megabytes

  attr_reader :iqdb_url, :http

  # Create a new IQDB API client.
  # @param iqdb_url [String] the base URL of the IQDB server
  # @param http [Danbooru::Http] the HTTP client to use
  def initialize(iqdb_url: Danbooru.config.iqdb_url.to_s, http: Danbooru::Http.internal)
    @iqdb_url = iqdb_url.chomp("/")
    @http = http
  end

  def enabled?
    iqdb_url.present?
  end

  concerning :QueryMethods do
    # Search for an image by file, URL, hash, or post ID.
    #
    # Fork: the matches are a list of posts, so at most the searcher's page
    # (User#listing_per_page_limit; ACCOUNT_LIMITS.md 2.4) -- asked of IQDB,
    # and kept, whatever IQDB returns.
    def search(post_id: nil, media_asset_id: nil, file: nil, hash: nil, url: nil, image_url: nil, file_url: nil, limit: 20, user: CurrentUser.user)
      limit = limit.to_i.clamp(1, [1000, user.listing_per_page_limit].min)
      target_url = url.presence || file_url.presence || image_url.presence

      if file.present?
        file = file.tempfile
      elsif target_url.present?
        file = download_file(target_url)
      elsif post_id.present?
        # Fork: a post or asset the searcher may not see, or whose image they
        # may not see (Post#visible?: banned, safe mode, level), is "not
        # found", as a missing one is -- IQDB took any id and searched with its
        # image. The asset's policy asks both.
        post = Post.find_visible!(post_id, user)
        raise ActiveRecord::RecordNotFound unless post.visible?(user)

        file = post.file(:"180x180")
      elsif media_asset_id.present?
        media_asset = MediaAsset.find(media_asset_id)
        raise ActiveRecord::RecordNotFound unless Pundit.policy!(user, media_asset).can_see_image?

        file = media_asset.variant("360x360").open_file
      end

      if hash.present?
        results = query_hash(hash, limit: limit)
      elsif file.present?
        results = query_file(file, limit: limit)
      else
        results = []
      end

      process_results(results, user: user).first(limit)
    ensure
      file.try(:close)
    end

    def download_file(url)
      extractor = Source::Extractor.find(url)

      if extractor.parsed_url.nil?
        raise Error, "#{url} is an invalid URL"
      elsif extractor.parsed_url.image_url?
        download_url = url
      elsif extractor.image_urls.size > 1
        raise Error, "#{url} has multiple images. Enter the URL of a single image"
      elsif extractor.image_urls.empty?
        raise Error, "#{url} has no images" if extractor.image_urls.empty?
      else
        download_url = extractor.image_urls.first
      end

      Source::Extractor.find(download_url).download_file!(download_url)
    rescue Danbooru::Http::Error => e
      raise Error, e.message
    end

    # Transform the JSON returned by IQDB to add the full post data for each match.
    #
    # @param matches [Array<Hash>] the array of IQDB matches
    # @return [Array<Hash>] the array of IQDB matches with `post:` keys added
    # Fork: a match the searcher may not see (Post#hidden_from?) is dropped,
    # as a missing post is. Upstream returned every match, hidden posts
    # included, with their tags, source and uploader.
    def process_results(matches, user: CurrentUser.user)
      posts = Post.includes(:media_asset).where(id: matches.pluck("post_id")).reject { |post| post.hidden_from?(user) }.index_by(&:id)

      matches = matches.filter_map do |match|
        post = posts[match["post_id"]]

        # IQDB returns relatively high scores for bad matches, with most results in the 50%-70% range being false
        # positives and results above 70% or so being potential matches. This uses a power curve to lower scores such
        # that a score of 70% becomes 50%, so that >50% is considered a potential match.
        #
        # Fork: a negative score (an unrelated image) counts as 0 before the square, which would otherwise make it a
        # match far above 100 (coordinator #3157).
        score = 100 * ((match["score"].clamp(0..) / 100.0)**2)

        next if post.nil?
        { **match, score: score, post: post }.compact.with_indifferent_access
      end

      matches.sort_by { |match| -match["score"] }
    end
  end

  # Add a post to IQDB.
  #
  # Fork: not a sound clip. Its preview is its waveform, and every waveform
  # looks like every other, so a similar-image search would match clips by
  # nothing they share.
  #
  # @param post [Post] the post to add
  def add_post(post)
    return unless enabled? && post.has_preview? && !post.is_audio?
    preview_file = post.file(:"180x180")
    add(post.id, preview_file)
  end

  concerning :HttpMethods do
    # Search for an image in IQDB by hash.
    # @param hash [String] the IQDB hash to search
    def query_hash(hash, limit: 20)
      request(:post, "query", params: { hash: hash, limit: limit })
    end

    # Search for an image file in IQDB.
    # @param file [File] the image to search
    def query_file(file, limit: 20)
      # Fork: refuse before anything is decoded. MediaFile.open only reads the file's leading bytes to name its type;
      # validating a video or an ugoira probes and decodes the whole of it.
      raise Error, "File is too large to search by (max size: #{MAX_QUERY_FILE_SIZE.to_fs(:human_size)}). Search by a smaller copy, or by post." if file.size > MAX_QUERY_FILE_SIZE
      media_file = MediaFile.open(file)
      raise Error, "Search by a still image (JPEG, PNG, GIF, WebP or AVIF), or by post." unless media_file.is_image?
      MediaAsset.validate_media_file!(media_file, CurrentUser.user)

      preview = media_file.preview!(180, 180)
      file = HTTP::FormData::File.new(preview)
      request(:post, "query", form: { file: file }, params: { limit: limit })
    ensure
      preview&.close
    end

    # Add a post to IQDB.
    # @param post_id [Integer] the post to add
    # @param file [File] the image to add
    def add(post_id, file)
      file = HTTP::FormData::File.new(file)
      request(:post, "images/#{post_id}", form: { file: file })
    end

    # Remove an image from IQDB.
    # @param post_id [Integer] the post to remove
    def remove(post_id)
      request(:delete, "images/#{post_id}")
    end

    # Send a request to IQDB.
    # @param method [String] the HTTP method
    # @param url [String] the IQDB url
    # @param options [Hash] the URL params to send
    def request(method, url, **options)
      return [] if !enabled?
      response = http.timeout(30).send(method, "#{iqdb_url}/#{url}", **options)
      raise Error, "IQDB error: #{response.parse[:message]}" if response.status != 200
      response.parse
    end
  end
end
