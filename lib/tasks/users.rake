namespace :users do
  desc "Give an account admin rights (the in-app user management). EMAIL=you@example.com"
  task grant_admin: :environment do
    email = ENV.fetch("EMAIL") { abort "Usage: bin/rails users:grant_admin EMAIL=you@example.com" }.strip.downcase
    user = User.find_by("LOWER(email) = ?", email) or abort "No user with email #{email}"
    abort "The demo account can't be an admin." if user.demo_account?

    user.update!(admin: true)
    puts "#{user.email} is now an admin."
  end

  desc "Take admin rights away. EMAIL=someone@example.com"
  task revoke_admin: :environment do
    email = ENV.fetch("EMAIL") { abort "Usage: bin/rails users:revoke_admin EMAIL=someone@example.com" }.strip.downcase
    user = User.find_by("LOWER(email) = ?", email) or abort "No user with email #{email}"

    user.update!(admin: false)
    puts "#{user.email} is no longer an admin."
  end
end
