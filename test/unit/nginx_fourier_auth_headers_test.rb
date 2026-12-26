require "test_helper"

# fourier-auth trusts two headers only from the booru itself: the verified
# Matrix identity and the Login Help secret. The booru reaches fourier-auth on
# the docker network, so every nginx block that passes a visitor's request on to
# fourier-auth clears both, and a visitor cannot send either through the booru.
class NginxFourierAuthHeadersTest < ActiveSupport::TestCase
  INTERNAL_HEADERS = %w[X-Fourier-Identity X-Fourier-Login-Help].freeze

  def fourier_auth_blocks
    nginx = Rails.root.join("config/nginx.conf").read
    nginx.scan(/^\s*location\s+([^{]+?)\s*\{(.*?)^\s*\}/m).select { |_, body| body.include?("fourier-auth:") }
  end

  should "find the blocks that pass requests on to fourier-auth" do
    assert_equal(["/fourier/", "= /__fourier_verify"], fourier_auth_blocks.map(&:first))
  end

  should "clear the headers fourier-auth trusts from the booru alone, in every block that reaches it" do
    fourier_auth_blocks.each do |location, body|
      INTERNAL_HEADERS.each do |header|
        assert_match(/^\s*proxy_set_header\s+#{Regexp.escape(header)}\s+"";/, body, "location #{location} must clear #{header}")
      end
    end
  end
end
