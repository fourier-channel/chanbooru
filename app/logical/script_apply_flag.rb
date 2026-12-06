# frozen_string_literal: true

require "optparse"

# The one option of a maintenance script that writes only when asked: --apply,
# by its whole name. OptionParser completes an unambiguous prefix by default,
# so -a, --a and --ap would all mean --apply; a write is asked for by its whole
# name, and anything else exits 2 naming the fix. Without --apply the script is
# a dry run.
module ScriptApplyFlag
  module_function

  # @param argv [Array<String>] the script's ARGV; a bare "--" is ignored
  # @return [Boolean] whether --apply was given
  def parse!(argv)
    apply = false
    OptionParser.new do |opts|
      opts.require_exact = true
      opts.on("--apply") { apply = true }
    end.parse!(argv.reject { |arg| arg == "--" })
    apply
  rescue OptionParser::ParseError => e
    warn "FAIL: #{e.message}"
    warn "fix:  the only option is --apply, spelled out in full; run with none for a dry run."
    exit 2 # rubocop:disable Rails/Exit -- its only callers are runner scripts, which end here
  end
end
