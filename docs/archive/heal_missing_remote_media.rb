# frozen_string_literal: true
#
# Re-download remote avatars/headers whose DB filename is set but the backing
# object is missing from storage. Checks existence and, only for the missing
# ones, runs reset_avatar!/reset_header! (same heal as `tootctl accounts refresh`).
#
# ENV:
#   DRY_RUN=1        scan only: count missing, mutate nothing
#   SCOPE=engaged    engaged (default) = remote accts followed-by / following a
#                    local acct; 'all' = every remote acct with media
#   DOMAIN=mas.to    restrict to one remote domain (overrides SCOPE)
#   CONCURRENCY=4    worker threads (keep low; reset_* fetches remote servers)
#   START_ID=0       resume: only process accounts with id > START_ID
#   LIMIT=0          stop after N accounts (0 = no limit)
#   PROGRESS=500     log a progress line every N processed

dry_run     = ENV['DRY_RUN'] == '1'
scope_name  = ENV.fetch('SCOPE', 'engaged')
domain      = ENV['DOMAIN'].presence
concurrency = ENV.fetch('CONCURRENCY', '4').to_i
start_id    = ENV.fetch('START_ID', '0').to_i
limit       = ENV.fetch('LIMIT', '0').to_i
progress_n  = ENV.fetch('PROGRESS', '500').to_i

# --- build scope: remote accounts that reference avatar and/or header media ---
scope = Account.remote.where('avatar_file_name IS NOT NULL OR header_file_name IS NOT NULL')
scope = scope.where('accounts.id > ?', start_id) if start_id.positive?

if domain
  scope = scope.where(domain: domain)
elsif scope_name == 'engaged'
  local_ids   = Account.local.where(suspended_at: nil).select(:id)
  followed    = Follow.where(account_id: local_ids).select(:target_account_id)
  following   = Follow.where(target_account_id: local_ids).select(:account_id)
  engaged_ids = Account.remote.where(id: followed).or(Account.remote.where(id: following)).select(:id)
  scope = scope.where(id: engaged_ids)
end

# Materialize candidate ids up front (ints; cheap even at a few hundred k).
ids = scope.order(:id).pluck(:id)
ids = ids.first(limit) if limit.positive?
total = ids.size
puts "[heal] scope=#{domain ? "domain:#{domain}" : scope_name} candidates=#{total} dry_run=#{dry_run} concurrency=#{concurrency} start_id=#{start_id} limit=#{limit}"

# --- counters (mutex-guarded; threads update them) ---
mutex = Mutex.new
processed = 0
missing_av = 0
missing_hd = 0
healed_av = 0
healed_hd = 0
failed = 0
last_id = start_id

queue = Queue.new
ids.each { |id| queue << id }
concurrency.times { queue << :stop }

workers = Array.new(concurrency) do
  Thread.new do
    loop do
      id = queue.pop
      break if id == :stop
      begin
        ActiveRecord::Base.connection_pool.with_connection do
          account = Account.find(id)
          av_gone = account.avatar_file_name.present? && !account.avatar.exists?
          hd_gone = account.header_file_name.present? && !account.header.exists?

          if (av_gone || hd_gone) && !dry_run
            account.reset_avatar! if av_gone
            account.reset_header! if hd_gone
            account.save
          end

          mutex.synchronize do
            missing_av += 1 if av_gone
            missing_hd += 1 if hd_gone
            unless dry_run
              healed_av += 1 if av_gone
              healed_hd += 1 if hd_gone
            end
          end
        end
      rescue => e
        mutex.synchronize { failed += 1 }
        warn "[heal] FAIL id=#{id}: #{e.class}: #{e.message}"
      ensure
        mutex.synchronize do
          processed += 1
          last_id = id if id > last_id
          if (processed % progress_n).zero?
            puts "[heal] processed=#{processed}/#{total} missing_av=#{missing_av} missing_hd=#{missing_hd} " \
                 "healed_av=#{healed_av} healed_hd=#{healed_hd} failed=#{failed} max_done_id=#{last_id}"
          end
        end
      end
    end
  end
end
workers.each(&:join)

puts "[heal] DONE processed=#{processed} missing_av=#{missing_av} missing_hd=#{missing_hd} " \
     "healed_av=#{healed_av} healed_hd=#{healed_hd} failed=#{failed} max_done_id=#{last_id}"
puts "[heal] (dry run — nothing mutated; re-run without DRY_RUN to heal)" if dry_run
# Resume note: max_done_id is the highest id completed; threads finish out of
# order, so re-running with START_ID=max_done_id may re-check a small overlap.
# That is safe — already-healed accounts pass the exists? check and are skipped.
