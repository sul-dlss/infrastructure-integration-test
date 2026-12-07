# frozen_string_literal: true

module PageHelpers
  def reload_page_until_timeout!(text: '', num_seconds: Settings.timeouts.workflow, refresh_url: nil) # rubocop:disable Metrics/MethodLength,Metrics/CyclomaticComplexity
    Timeout.timeout(num_seconds) do
      loop do
        break unless page.has_text?('Use your security key', wait: 1) || page.has_text?('Secured by Duo', wait: 1)

        puts 'Hit 2FA page while refreshing and waiting for specific content, sleeping for a bit to allow authN'
        sleep 10

        next unless refresh_url.present? && page.has_text?('Login expired', wait: 1)

        puts "Hit login expiry page while refreshing and waiting for specific content, have target URL, visiting #{refresh_url}"
        visit refresh_url
        sleep 5
      end

      loop do
        found = block_given? ? yield : page.has_text?(text, wait: 1)
        if found
          # Do a final synchronous refresh.
          # Without this, the last (asynchronous) location.reload() might interfere with subsequent visits.
          puts "Found '#{text}' or block returned true, refreshing page one last time before finishing..."
          page.refresh
          break
        end

        # Check for workflow errors and bail out early. There is no recovering
        # from a workflow error. This selector is found on the Argo item page.
        #
        # A danger alert can occasionally be a stale one that Argo's flash-preservation JS keeps showing
        # across Turbo morph refreshes (e.g., after a transient race while a deposit closes the draft
        # version), rather than a genuine, persistent workflow error. A real error persists; a stale one
        # clears on the next full page reload, so only fail if it's still there after reloading once more.
        if page.has_css?('.alert-danger', wait: 0)
          page.execute_script('location.reload()')
          sleep 1
          expect(page).to have_no_css('.alert-danger', wait: 0)
        end

        puts "Refreshing page to look for '#{text}' or block..."
        # Non-blocking refresh
        page.execute_script('location.reload()')
        # This is async, so give it a chance to complete.
        sleep 1
      end
    end
  end

  # Some workflow steps fail due to race conditions or other temporary annoyances.
  #
  # This method provides a way to retry the last errored step in the specified workflow when there's an alert matching
  # workflow_retry_text.
  # It will stop retrying when the passed in block returns true, or if no block is given, when
  # expected_text is found in the page.
  # Bonus feature/complication: if the block returns a String instead of true or false, that string will be used to
  # choose which workflow is clicked into to reset the last step.  o_O
  #
  # @param expected_text [String,Regexp] the text that will end the refresh loop, if present and no block is provided.
  # @param workflow [String, nil] the workflow in which a step may need to be retried; if nil, no step is retried
  #   until the block returns a workflow
  # @param workflow_retry_text [String,Regexp] alert text that'll trigger retry of the last failed step of the specified workflow
  #
  # @yieldparam page [Capybara::Node::Document] the currrent page, from which we're retrying the workflow
  # @yieldreturn [boolean,String] done retrying the workflow if true, otherwise continue. if a String, override workflow param
  def reload_page_until_timeout_with_wf_step_retry!(expected_text: '',
                                                    workflow: 'accessionWF',
                                                    workflow_retry_text: '',
                                                    retry_wait: 5)
    Timeout.timeout(Settings.timeouts.workflow) do
      loop do
        if block_given?
          yield_val = yield(page)
          if yield_val == true
            # Do a final synchronous refresh.
            # Without this, the last (asynchronous) location.reload() might interfere with subsequent visits.
            page.refresh
            break
          end

          workflow = yield_val if yield_val.is_a?(String)
        elsif page.has_text?(expected_text, wait: 1)
          # Do a final synchronous refresh.
          # Without this, the last (asynchronous) location.reload() might interfere with subsequent visits.
          page.refresh
          break
        end

        retry_errored_wf_step!(workflow:, workflow_retry_text:, retry_wait:)

        # Non-blocking refresh
        page.execute_script('location.reload()')
      end
    end
  end

  private

  # Reruns the errored step of the workflow, if the page shows an alert matching workflow_retry_text.
  # Without a workflow (e.g., when the caller's block has yet to recognize the error), there is no step to rerun.
  def retry_errored_wf_step!(workflow:, workflow_retry_text:, retry_wait:)
    return unless workflow && page.has_css?('.alert-danger', wait: 0) && page.has_text?(workflow_retry_text)

    within('#document-history-section') do
      click_link_or_button workflow
    end
    select 'Rerun', from: 'status'
    confirm_message = 'You have selected to manually change the status. '
    confirm_message += 'This could result in processing errors. Are you sure you want to proceed?'
    accept_confirm(confirm_message) do
      click_link_or_button 'Save'
    end
    sleep retry_wait
  end
end

RSpec.configure { |config| config.include PageHelpers }
