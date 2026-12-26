require "test_helper"
require "open3"
require "net/http"
require "socket"

# Media lives in R2 and is served through the gate (danbooru_local_config.rb,
# media_asset_file_url). Only development and test keep images on a local
# volume, and only there may nginx serve /data from it. The config file is the
# same for both stacks, so /data answers 404 unless nginx's own environment
# says DANBOORU_SERVE_LOCAL_IMAGES=true, which only the dev compose file sets.
# Unset means 404: a stack that forgets the setting serves nothing.
#
# Proven on the real config, run by the openresty in the test image: only the
# listen port, the pid file and the image root are swapped for this test's own.
class NginxLocalImagesTest < ActiveSupport::TestCase
  NGINX_CONF = Rails.root.join("config/nginx.conf")
  PROD_COMPOSE = Rails.root.join("docker-compose.yaml")
  DEV_COMPOSE = Rails.root.join("docker-compose.dev.yaml")
  MD5 = "0123456789abcdef0123456789abcdef"
  IMAGE_PATH = "original/01/23/#{MD5}.jpg"

  def substitute(text, from, to)
    assert_equal 1, text.scan(from).size, "config/nginx.conf must contain #{from.inspect} exactly once"
    text.sub(from, to)
  end

  def openresty_conf(dir, port)
    conf = NGINX_CONF.read
    conf = substitute(conf, "listen 3000;", "listen 127.0.0.1:#{port};")
    conf = substitute(conf, "pid /tmp/nginx.pid;", "pid #{dir}/nginx.pid;")
    conf = substitute(conf, "root /images;", "root #{dir}/images;")
    File.write("#{dir}/nginx.conf", conf)
    FileUtils.cp("/usr/local/nginx/conf/mime.types", "#{dir}/mime.types")
    "#{dir}/nginx.conf"
  end

  # [status, body] for each path, from openresty started with `env` and
  # stopped by its own pid before returning.
  def fetch_with(env, *paths)
    dir = Dir.mktmpdir("nginx-local-images-")
    FileUtils.mkdir_p("#{dir}/images/#{File.dirname(IMAGE_PATH)}")
    File.write("#{dir}/images/#{IMAGE_PATH}", "made-up image bytes")
    port = TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
    conf = openresty_conf(dir, port)

    pid = Process.spawn(env, "/usr/local/bin/openresty", "-p", dir, "-c", conf, unsetenv_others: true, out: "#{dir}/out.log", err: "#{dir}/err.log")
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 15
    begin
      TCPSocket.new("127.0.0.1", port).close
    rescue Errno::ECONNREFUSED
      assert_nil Process.wait(pid, Process::WNOHANG), "openresty exited: #{File.read("#{dir}/err.log")}"
      flunk "openresty did not listen within 15s: #{File.read("#{dir}/err.log")}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.1
      retry
    end

    paths.map do |path|
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}#{path}"))
      [response.code.to_i, response.body]
    end
  ensure
    if pid
      Process.kill("TERM", pid)
      Process.wait(pid)
    end
    FileUtils.rm_rf(dir) if dir
  end

  def image_urls
    ["/data/#{IMAGE_PATH}", "/data/#{IMAGE_PATH}?download=1", "/data/original/01/23/__tag_name__#{MD5}.jpg"]
  end

  context "nginx's /data" do
    should "answer 404 when the setting is unset, for every shape of image URL" do
      fetch_with({}, *image_urls).each_with_index do |(status, body), i|
        assert_equal 404, status, image_urls[i]
        assert_not_includes body.to_s, "made-up image bytes", image_urls[i]
      end
    end

    should "answer 404 for any value but true" do
      %w[false 1 yes TRUE].each do |value|
        status, = fetch_with({ "DANBOORU_SERVE_LOCAL_IMAGES" => value }, "/data/#{IMAGE_PATH}").first
        assert_equal 404, status, value
      end
    end

    should "serve the local volume when the setting is true" do
      fetch_with({ "DANBOORU_SERVE_LOCAL_IMAGES" => "true" }, *image_urls).each_with_index do |(status, body), i|
        assert_equal 200, status, image_urls[i]
        assert_equal "made-up image bytes", body, image_urls[i]
      end
    end
  end

  context "the compose files" do
    should "give the production nginx neither the image volume nor the setting" do
      nginx = YAML.load_file(PROD_COMPOSE, aliases: true).dig("services", "nginx")
      targets = Array(nginx["volumes"]).map { |v| v.is_a?(Hash) ? v["target"] : v.to_s.split(":")[1] }
      assert_not_includes targets, "/images"
      assert_not nginx["environment"].to_h.key?("DANBOORU_SERVE_LOCAL_IMAGES")
    end

    should "set the setting on the dev nginx, which serves the dev volume" do
      nginx = YAML.load_file(DEV_COMPOSE, aliases: true).dig("services", "nginx")
      assert_equal "true", nginx["environment"].to_h["DANBOORU_SERVE_LOCAL_IMAGES"]
    end
  end
end
