# frozen_string_literal: true

class HomeController < ApplicationController
  def index
    render inline: <<~HTML
      <!DOCTYPE html>
      <html>
        <head>
          <title>LiveCable Test App</title>
          <meta name="csrf-token" content="<%= form_authenticity_token %>">
          <%= javascript_importmap_tags %>
        </head>
        <body>
          <h1>LiveCable Integration Tests</h1>
          <ul>
            <li><a href="/counter">Counter Component Test</a></li>
            <li><a href="/children">Children Components Test</a></li>
            <li><a href="/recursive">Recursive Component Test</a></li>
          </ul>
        </body>
      </html>
    HTML
  end

  def counter; end
  def comment_threads; end
  def idea_board; end
  def row_forms; end
  def comment_replies; end
  def children; end
  def table_rows; end
  def shelf; end
  def recursive; end
  def form_test; end
  def error_test; end
  def error_on_subscribe_test; end
  def local_vars; end
  def checklist; end
  def compound; end
  def plain_erb; end
  def draft_form; end
  def plain_guard; end
  def render_component; end
  def loading; end
  def event_test; end
  def tenant; end
  def whoami; end
  def shell; end
  def lanes; end
  def toggle; end
  def toggle_props; end
  def lost_frame; end
  def panel; end
  def shell_frame; end
  def shell_stream; end
  def replace_shell; end
  def chat_test; end
  def chat; end
  def lobby; end
  def inbox; end
  def ticker; end
  def composer; end
  def reactive_inputs; end
  def size_picker; end
  def live_partials; end
  def chores; end
  def focus_test; end
  def page_context; end
  def framed_page_context; end
  def rejected; end
  def revocable; end
  def guest_list; end
  def card_board; end
  def card_stack; end
  def row_mover; end
  def helper_rows; end
  def note_pad; end
  def long_list; end

  def page_context_submitted
    render plain: 'submitted'
  end

  # Stand-ins for what an application does around sign-in and sign-out:
  # signs someone in, Devise rotates the session's CSRF token on sign-in, and
  # an application disconnects a user's sockets on sign-out. None may leave an
  # open socket wedged or acting for the wrong person.
  def rotate_session_token
    session[:_csrf_token] = SecureRandom.base64(32)
    head :ok
  end

  def sign_in
    cookies[:dummy_user] = params[:user]
    redirect_to '/whoami'
  end

  def disconnect_sockets
    ActionCable.server.remote_connections.where(current_user: 'guest').disconnect
    head :ok
  end

  def revoke_session
    cookies[:dummy_user] = 'revoked'
    disconnect_sockets
  end
end
