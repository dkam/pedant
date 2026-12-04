# Public status pages (ADR 0040): /status/<key> on Pedant, and / on a page's
# own host, where config/routes.rb sends everything else to #not_found.
#
# Not an ApplicationController: no sign-in, no session, and no browser check,
# so it answers anyone, sets no cookie, and can be cached for a moment in
# front of the app. Booko links it from every page.
class StatusPagesController < ActionController::Base
  CACHE_FOR = 30.seconds

  layout "status"
  # Nothing here takes a form, and a POST to the status host is answered 404.
  skip_forgery_protection

  def show
    page = params[:page] ? StatusPage.find_by(key: params[:page]) : StatusPage.for_host(request.host)
    return head :not_found unless page

    expires_in CACHE_FOR, public: true
    @status = Readout::StatusPage.new(page)
  end

  def not_found
    head :not_found
  end
end
