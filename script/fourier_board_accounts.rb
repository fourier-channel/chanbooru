# frozen_string_literal: true

# Make the sessions' board accounts and their forum-only api keys
# (app/logical/board_accounts.rb says which and why).
#
#   bin/rails runner script/fourier_board_accounts.rb              dry run
#   bin/rails runner script/fourier_board_accounts.rb -- --apply   write
#   ... -- --apply --replace     revoke each board key and mint anew
#
# The dry run names each account, whether it exists and whether it has its
# board key, and says why a missing name would be refused.
#
# --apply writes STDOUT ONLY the minted keys, one line each,
# COHERENCE_BOARD_KEY_<ACCOUNT>=<key>, for `coherence board-keys` to read
# from a pipe: never run it where stdout is a terminal. Everything else goes
# to stderr, ending with the FOURIER_BOARD_ACCOUNT_IDS line the booru's
# .env.local needs.
require "optparse"

apply = false
replace = false
parser = OptionParser.new do |opts|
  # A write is asked for by its whole name, never an abbreviation.
  opts.require_exact = true
  opts.on("--apply") { apply = true }
  opts.on("--replace") { replace = true }
end
begin
  parser.parse!(ARGV.reject { |arg| arg == "--" })
rescue OptionParser::ParseError => e
  warn "FAIL: #{e.message}"
  warn "fix:  the options are --apply and --replace, spelled out in full; run with none for a dry run."
  exit 2
end

unless apply
  BoardAccounts.plan.each do |name, user, key|
    if user
      puts "#{name}\t##{user.id}\t#{user.level_string}\t#{key ? "has its board key" : "board key to mint"}"
    else
      candidate = User.new(BoardAccounts.new_account(name))
      verdict = candidate.valid? ? "to create as Member" : "REFUSED: #{candidate.errors.full_messages.join("; ")}"
      puts "#{name}\t-\t-\t#{verdict}"
    end
  end
  puts "DRY RUN, nothing written; run again with -- --apply, its stdout piped into coherence board-keys"
  exit 0
end

if $stdout.tty?
  warn "FAIL: stdout is a terminal, and --apply writes api keys to it."
  warn "fix:  pipe it into coherence board-keys (SESSION_COMMS sec 3d)."
  exit 2
end

minted = BoardAccounts.apply!(log: ->(line) { warn line }, replace: replace)
minted.each { |name, key| $stdout.puts "#{BoardAccounts.env_name(name)}=#{key}" }
ids = BoardAccounts.plan.map { |_, user, _| user.id }.sort
warn "FOURIER_BOARD_ACCOUNT_IDS=#{ids.join(",")}"
