# frozen_string_literal: true

require 'tempfile'

# Helpers for registering, depositing, and checking objects in Argo-B3
module ArgoB3Helpers # rubocop:disable Metrics/ModuleLength
  def expect_files_on_object_page(druid:, filenames:, absent_filenames: [])
    visit "#{Settings.argo_b3_url}/objects/#{druid}"
    expect(page).to have_css('h2', text: 'Deposited')
    find_by_id('files-tab').click
    within('#files-pane') do
      # Folders render collapsed, and nested files are labelled by basename under their folder row.
      all(:button, 'Expand all', wait: 2).each(&:click)
      filenames.each { |filename| expect(page).to have_css('tbody th', exact_text: File.basename(filename)) }
      absent_filenames.each { |filename| expect(page).to have_no_css('tbody th', exact_text: File.basename(filename)) }
    end
  end

  # @param files [Hash<String, Hash>] keyed by filename, with :size (Regexp), :mime_type, and optional :role
  def expect_file_details_on_object_page(druid:, files:)
    visit "#{Settings.argo_b3_url}/objects/#{druid}"
    find_by_id('files-tab').click
    within('#files-pane') do
      # The technical metadata rows are hidden, so are not counted.
      expect(page).to have_css('tbody tr', count: files.size)
      files.each do |filename, file|
        # Found by the row header, since a row's toggle button also names the file (in visually hidden text).
        row = find(:xpath, ".//tbody/tr[th[normalize-space()='#{filename}']]")
        # Checked separately so the assertion doesn't depend on column order.
        expect(row).to have_text(file[:size])
        expect(row).to have_text(file[:mime_type])
      end
    end

    # Roles are only shown on the Structure tab.
    find_by_id('structure-tab').click
    within('#structure-pane') do
      files.each do |filename, file|
        next unless file[:role]

        row = find('tbody tr', text: /\A#{Regexp.escape(filename)}\s/)
        expect(row.all('td')[6]).to have_text(file[:role])
      end
    end
  end

  # Reads the druids from the registration report of the current bulk action page.
  # @return [Hash<String, String>] druids keyed by source ID
  def registered_druids(source_ids:)
    # The bulk action page refreshes itself until it is complete, when it shows the registration report.
    report_table = find_by_id('bulk-action-registration-report-table', wait: Settings.timeouts.bulk_action)
    source_ids.to_h do |source_id|
      # The first column is the bare druid.
      [source_id, "druid:#{report_table.find('tr', text: source_id).first('td').text.strip}"]
    end
  end

  # @param folders [Hash<String, Hash>] keyed by druid, with the :folder on the mount and expected :file_count
  # @param deposit_type [String] new item or redeposit
  # @param version_description [String] only for redeposits, since it is fixed for new items
  def deposit_multiple_items(description:, mount_path:, folders:, deposit_type:, version_description: nil)
    visit Settings.argo_b3_url
    click_button 'Deposit multiple items'
    expect(page).to have_css('h1', text: 'Multi-item deposit')

    discover_files(description:, mount_path:, folders:)
    check_files(folders:, deposit_type:)
    start_deposit(druids: folders.keys, version_description:)
  end

  # Deposits a registered item without adding files, e.g., so that its version is closed.
  def deposit_without_files(druid:)
    visit "#{Settings.argo_b3_url}/objects/#{druid}"
    click_link 'Edit item'
    find_by_id('deposit-tab').click
    click_button 'Deposit', type: 'submit'
    # The show page refreshes itself as the deposit progresses.
    expect(page).to have_css('h2', text: 'Deposited', wait: Settings.timeouts.workflow)
  end

  # Starts a Download files bulk action from the Files tab and downloads its zip.
  # @return [Hash<String, String>] the content of each zipped file, keyed by its filepath
  def download_all_files(druid:)
    clear_downloads
    visit "#{Settings.argo_b3_url}/objects/#{druid}"
    find_by_id('files-tab').click
    within('#files-pane') { click_button 'Start download files bulk action' }
    expect(page).to have_text('Download files bulk action created')
    # Visited directly, since the toast linking to bulk actions fades out.
    visit "#{Settings.argo_b3_url}/bulk_actions"
    # The row's Action column links to the bulk action; its Description column identifies the druid.
    within('#bulk-actions-history-table tr', text: "Files for #{druid}") do
      click_link 'Download files'
    end
    # The page refreshes itself until complete; the counts are total / succeeded / failed.
    within('#bulk-action-status') { expect(page).to have_text('1 / 1 / 0', wait: Settings.timeouts.bulk_action) }
    # Visible text only, so the link's visually hidden " for Bulk action ..." isn't matched.
    find(:link, text: /\AFiles\b/).click
    downloaded_zip_contents
  end

  private

  def discover_files(description:, mount_path:, folders:)
    fill_in 'Describe this deposit', with: description
    Tempfile.create(['argo_b3_manifest', '.csv']) do |manifest|
      manifest.write(CSV.generate do |csv|
        csv << %w[druid folder]
        folders.each { |druid, folder| csv << [druid, folder[:folder]] }
      end)
      manifest.close
      attach_file('Upload manifest file', manifest.path)
      choose 'Select files from mount'
      fill_in 'Mount path', with: mount_path
      click_button 'Discover files and check manifest'
      # The page refreshes itself until discovery is complete.
      expect(page).to have_text('No errors with manifest', wait: Settings.timeouts.bulk_action)
    end
    click_button 'Next'
  end

  def check_files(folders:, deposit_type:)
    choose 'Publish and preserve all files'
    click_button 'Check files'
    expect(page).to have_css('h2', text: 'Results of checking files', wait: Settings.timeouts.bulk_action)
    folders.each do |druid, folder|
      # The druid links to the object in a new tab, with visually hidden text saying so, which is matched as row text.
      druid_cell = /#{bare_druid(druid)}\s+(?:\(opens in new tab\)\s+)?/
      expect(page).to have_css(
        'tr',
        text: /#{druid_cell}#{Regexp.escape(folder[:folder])}\s+#{folder[:file_count]}\s+OK\s+.+\s+#{deposit_type}/
      )
    end
    click_button 'Next'
  end

  def start_deposit(druids:, version_description:)
    fill_in 'Version description', with: version_description if version_description
    click_button 'Check version status and deposit'
    expect(page).to have_css('h2', text: 'Deposit status', wait: Settings.timeouts.bulk_action)
    # The page refreshes itself as the deposits progress.
    druids.each do |druid|
      expect(page).to have_css('tbody tr', text: /#{bare_druid(druid)}\s+Deposited/, wait: Settings.timeouts.workflow)
    end
  end
end

RSpec.configure { |config| config.include ArgoB3Helpers }
