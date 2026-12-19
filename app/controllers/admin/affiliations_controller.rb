# frozen_string_literal: true

module Admin
  # The affiliations tracker (coordinator #537, design #841, route #2588): the
  # programs the site takes part in or is looking at, each with its dated
  # status history, where its links are placed and their disclosures, and its
  # earnings by period. Admin only, to read and to edit (AffiliateProgramPolicy).
  #
  # One GET and one PATCH. Like Admin::UsersController#update, every change
  # made from the page goes through #update and is told apart by what the form
  # sends. Whoever records a change is the admin signed in; a new program
  # starts as researching, dated today.
  class AffiliationsController < ApplicationController
    rescue_from ActiveRecord::RecordInvalid do |e|
      refuse("Nothing was changed: #{e.record.errors.full_messages.join("; ")}.")
    end

    def show
      authorize AffiliateProgram
      @programs = programs
    end

    def update
      authorize AffiliateProgram
      return save_program(params.expect(program: %i[id name network notes])) if params[:program].present?
      return record_status(params.expect(status_change: %i[program_id status changed_on])) if params[:status_change].present?
      return save_placement(params.expect(placement: %i[program_id id location disclosure live])) if params[:placement].present?
      return save_earning(params.expect(earning: %i[program_id period_start period_end amount currency])) if params[:earning].present?
      return remove(AffiliatePlacement, params[:remove_placement], "Placement removed.") if params[:remove_placement].present?
      return remove(AffiliateEarning, params[:remove_earning], "Earnings removed.") if params[:remove_earning].present?

      refuse("Nothing was changed: the form sent no change. Use one of the forms on this page.")
    end

    private

    def programs
      AffiliateProgram.includes(:placements, :earnings, history: :recorder).order(:name)
    end

    def save_program(attrs)
      if attrs[:id].present?
        program = AffiliateProgram.find(attrs[:id])
        program.update!(attrs.slice(:name, :network, :notes))
        done("#{program.name} saved.")
      else
        program = AffiliateProgram.start!(name: attrs[:name], network: attrs[:network], notes: attrs[:notes].to_s, by: CurrentUser.user, on: Date.current)
        done("#{program.name} added, researching from today.")
      end
    end

    def record_status(attrs)
      program = AffiliateProgram.find(attrs[:program_id])
      program.record_status!(attrs[:status], on: attrs[:changed_on], by: CurrentUser.user)
      done("#{program.name} is now #{program.status}.")
    end

    def save_placement(attrs)
      program = AffiliateProgram.find(attrs[:program_id])
      placement = attrs[:id].present? ? program.placements.find(attrs[:id]) : program.placements.build
      placement.update!(location: attrs[:location], disclosure: attrs[:disclosure], live: attrs[:live] == "1")
      done(placement.fault? ? "Placement saved. It is live with no disclosure: that is a fault until a disclosure is added." : "Placement saved.")
    end

    def save_earning(attrs)
      program = AffiliateProgram.find(attrs[:program_id])
      program.earnings.create!(attrs.except(:program_id).merge(recorder: CurrentUser.user))
      done("Earnings recorded for #{program.name}.")
    end

    def remove(model, id, notice)
      model.find(id).destroy!
      done(notice)
    end

    def done(notice)
      redirect_to admin_affiliations_path, notice: notice
    end

    # Re-rendered rather than redirected, so the page shows the error beside
    # the forms; nothing was written.
    def refuse(message)
      flash.now[:notice] = message
      @programs = programs
      render :show, status: 422
    end
  end
end
