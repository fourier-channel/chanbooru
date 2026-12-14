require "test_helper"

# The media door and the R2 store are tracked code (coordinator #2009). Until
# then they lived only in the untracked config/danbooru_local_config.rb, so a
# checkout without that file -- the cloud gate runner's -- could not test the
# code that serves every image, and a test of it skipped. The deployment's
# VALUES (where the door and the homeserver are, the bucket) stay outside the
# repo; these tests supply test values.
class FourierMediaDoorTest < ActiveSupport::TestCase
  ORIGIN = "https://chat.example"
  GATE = "/gate"

  def variant_of(source:, type:)
    md5 = SecureRandom.hex(16)
    asset = create(:media_asset, md5: md5, file_ext: "jpg")
    as(create(:builder_user)) { create(:post, tag_string: "landscape", md5: md5, media_asset: asset, source: source) }
    asset.reload.variant(type)
  end

  context "The test environment" do
    should "load no local config, on any box" do
      assert_not defined?(Danbooru::CustomConfiguration), "config/danbooru_local_config.rb was loaded under test"
      assert_instance_of Danbooru::Configuration, Danbooru.config.config
    end
  end

  context "The media door, deployed" do
    setup do
      Rails.env.stubs(:local?).returns(false)
      Danbooru.config.stubs(:fourier_media_origin).returns(ORIGIN)
      Danbooru.config.stubs(:fourier_gate_path).returns(GATE)
    end

    should "send a Matrix post to the homeserver's own media URL, sized for a thumbnail" do
      variant = variant_of(source: "mxc://chat.example/abc", type: :"360x360")
      assert_equal "#{ORIGIN}/_matrix/client/v1/media/thumbnail/chat.example/abc?width=360&height=360&method=scale", Danbooru.config.media_asset_file_url(variant, "")
    end

    should "send a Matrix post's original to the homeserver's download URL" do
      variant = variant_of(source: "mxc://chat.example/abc", type: :original)
      assert_equal "#{ORIGIN}/_matrix/client/v1/media/download/chat.example/abc", Danbooru.config.media_asset_file_url(variant, "")
    end

    should "send any other post through the gate by its md5, sized when it is a variant" do
      variant = variant_of(source: "https://site.example/a.jpg", type: :sample)
      md5 = variant.media_asset.md5
      assert_equal "#{GATE}/booru/#{md5}.jpg?w=850&h=850", Danbooru.config.media_asset_file_url(variant, "")
      original = variant.media_asset.variant(:original)
      assert_equal "#{GATE}/booru/#{md5}.jpg", Danbooru.config.media_asset_file_url(original, "")
    end

    should "pass the door's own URLs through the store untouched" do
      store = StorageManager::FourierR2.new(bucket: "bucket", base_url: "https://booru.example/data")
      assert_equal "#{GATE}/booru/x.jpg", store.file_url("#{GATE}/booru/x.jpg")
      assert_equal "#{ORIGIN}/_matrix/x", store.file_url("#{ORIGIN}/_matrix/x")
      assert_equal "https://booru.example/data/original/ab/cd/x.jpg", store.file_url("/original/ab/cd/x.jpg"), "control: its own files get the base"
    end

    should "refuse, naming the setting and its fix, when the homeserver is not configured" do
      Danbooru.config.stubs(:fourier_media_origin).returns(nil)
      variant = variant_of(source: "mxc://chat.example/abc", type: :"360x360")
      error = assert_raises(RuntimeError) { Danbooru.config.media_asset_file_url(variant, "") }
      assert_match(/fourier_media_origin is not set.*fix:.*danbooru_local_config\.rb/, error.message)
    end

    should "refuse, naming the setting and its fix, when the gate is not configured" do
      Danbooru.config.stubs(:fourier_gate_path).returns(nil)
      variant = variant_of(source: "https://site.example/a.jpg", type: :sample)
      error = assert_raises(RuntimeError) { Danbooru.config.media_asset_file_url(variant, "") }
      assert_match(/fourier_gate_path is not set.*fix:.*danbooru_local_config\.rb/, error.message)
    end
  end

  context "The media door, in development and test" do
    should "serve upstream's path from the local store" do
      variant = variant_of(source: "mxc://chat.example/abc", type: :"360x360")
      assert_equal Danbooru.config.media_asset_file_path(variant), Danbooru.config.media_asset_file_url(variant, "")
    end
  end

  context "The store" do
    should "be R2 when deployed, named by R2_BUCKET" do
      Rails.env.stubs(:local?).returns(false)
      with_env("R2_BUCKET" => "bucket") do
        store = Danbooru::Configuration.new.storage_manager
        assert_instance_of StorageManager::FourierR2, store
        assert_equal "bucket", store.bucket
      end
    end

    should "refuse, naming R2_BUCKET and its fix, when deployed without it" do
      Rails.env.stubs(:local?).returns(false)
      with_env("R2_BUCKET" => nil) do
        error = assert_raises(RuntimeError) { Danbooru::Configuration.new.storage_manager }
        assert_match(/R2_BUCKET is not set.*fix:/, error.message)
      end
    end

    should "be the local store in development and test" do
      assert_instance_of StorageManager::Local, Danbooru::Configuration.new.storage_manager
    end

    should "keep fourier-sampling's key layout, and leave a path it does not know on rclone's" do
      store = StorageManager::FourierR2.new(bucket: "bucket", base_url: "https://booru.example/data")
      md5 = "f2b6#{"0" * 28}"
      assert_equal ":s3:bucket/media/#{md5}.png", store.key("/original/f2/b6/#{md5}.png")
      assert_equal ":s3:bucket/variants/#{md5}/sample.jpg", store.key("/sample/f2/b6/sample-#{md5}.jpg")
      assert_equal ":s3:bucket/variants/#{md5}/180x180.jpg", store.key("/180x180/f2/b6/#{md5}.jpg")
      assert_equal ":s3:bucket/variants/#{md5}/720x720.webp", store.key("/720x720/f2/b6/#{md5}.webp")
      assert_equal ":s3:bucket/other/thing.png", store.key("/other/thing.png")
    end

    should "never rewrite an original, which its key names by its own bytes, and overwrite a variant" do
      store = StorageManager::FourierR2.new(bucket: "bucket", base_url: "https://booru.example/data")
      md5 = "f2b6#{"0" * 28}"
      file = Struct.new(:path).new("/tmp/x")
      store.expects(:rclone).with("copyto", "--ignore-existing", "/tmp/x", ":s3:bucket/media/#{md5}.png")
      store.store(file, "/original/f2/b6/#{md5}.png")
      store.expects(:rclone).with("copyto", "/tmp/x", ":s3:bucket/variants/#{md5}/180x180.jpg")
      store.store(file, "/180x180/f2/b6/#{md5}.jpg")
    end
  end

  context "The frame-ancestor list" do
    should "default closed outside the test env" do
      Rails.env.stubs(:test?).returns(false)
      assert_equal [], Danbooru::Configuration.new.frame_ancestor_origins
    end
  end

  def with_env(values)
    saved = values.keys.index_with { |k| ENV.fetch(k, nil) }
    values.each { |k, v| ENV[k] = v }
    yield
  ensure
    saved.each { |k, v| ENV[k] = v }
  end
end
