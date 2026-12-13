# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A child its parent renders again with nothing changed for it' do
  include LiveCable::Testing

  after { Live::KeptVariant.mode = 'first' }

  def cell(board, id)
    board.connection.get_component("kept_cell/#{id}")
  end

  def render_counts(board, *ids)
    ids.map { |id| cell(board, id).render_count }
  end

  def children_sent(board)
    board.broadcasts(:_refresh).flat_map { |frame| frame[:_refresh].fetch(:c, {}).keys }
  end

  it "isn't rendered, and keeps what the page shows" do
    board = live_mount('kept_board')
    board.clear_broadcasts

    board.perform(:retitle)

    expect(render_counts(board, 'cell-1', 'cell-2', 'framed')).to eq([1, 1, 1])
    expect(children_sent(board)).to be_empty
    expect(board.rendered).to have_css('li[data-board="Board!"] [data-testid="cell-1"]', text: 'one 0 false')
    expect(board.rendered).to have_css('section[data-label="Board!"] [data-testid="cell-0"]', text: 'framed')
  end

  it 'renders only the child whose prop its parent changed in place' do
    board = live_mount('kept_board')
    board.clear_broadcasts

    board.perform(:rename)

    expect(render_counts(board, 'cell-1', 'cell-2')).to eq([1, 2])
    expect(children_sent(board)).to eq(['kept_cell/cell-2'])
    expect(board.rendered).to have_css('[data-testid="cell-2"]', text: 'TWO')
  end

  it 'renders the children a shared change reached along with their parent' do
    board = live_mount('kept_board')

    board.perform(:highlight_and_retitle)

    expect(render_counts(board, 'cell-1', 'cell-2')).to eq([2, 2])
    expect(board.rendered).to have_css('[data-testid="cell-1"]', text: 'one 0 true')
  end

  it 'keeps a subscribed child as its own last render showed it' do
    board = live_mount('kept_board')
    first = board.subscribe_child('kept_cell/cell-1')
    first.perform(:click)

    board.perform(:retitle)

    expect(render_counts(board, 'cell-1')).to eq([2])
    expect(board.rendered).to have_css('li[data-board="Board!"] [data-testid="cell-1"]', text: 'one 1 false')
  end

  it 'still renders a subscribed grandchild that changed while its parent kept the child holding it' do
    board = live_mount('kept_board')
    board.subscribe_child('kept_cell/cell-1')
    tally = board.subscribe_child('kept_tally/in-1')
    tally.clear_broadcasts

    board.perform(:retitle_and_tally)

    expect(tally.broadcasts(:_refresh).size).to eq(1)
    expect(board.rendered).to have_css('[data-testid="in-1"]', exact_text: '1')
  end

  it 'sends only its status when it subscribes after its parent kept it' do
    board = live_mount('kept_board')
    board.perform(:retitle)

    first = board.subscribe_child('kept_cell/cell-1')

    expect(first.broadcasts).to eq([{ _status: 'subscribed', id: 'kept_cell/cell-1', _subscribed: true }])
  end

  it 'keeps showing what a child was created with when its parent passes it a new value' do
    board = live_mount('kept_board')
    board.clear_broadcasts

    board.perform(:replace)

    expect(render_counts(board, 'cell-2')).to eq([1])
    expect(children_sent(board)).to be_empty
    expect(board.rendered).to have_css('[data-testid="cell-2"]', text: 'two')
  end

  it 'builds a child its parent dropped and renders again' do
    board = live_mount('kept_board')
    dropped = cell(board, 'cell-1')
    board.perform(:drop_first)
    board.clear_broadcasts

    board.perform(:restore_first)

    expect(cell(board, 'cell-1')).not_to equal(dropped)
    expect(children_sent(board)).to contain_exactly('kept_cell/cell-1', 'kept_tally/in-1')
    expect(board.rendered).to have_css('[data-testid="cell-1"]', text: 'one again')
  end

  it 'renders a child whose template changed' do
    board = live_mount('kept_board')
    Live::KeptVariant.mode = 'second'

    board.perform(:retitle)

    expect(board.rendered).to have_css('[data-testid="variant"]', text: 'second')
  end

  it 'renders a child whose template went back from one without .live.erb' do
    board = live_mount('kept_board')
    Live::KeptVariant.mode = 'plain'
    board.perform(:retitle)
    Live::KeptVariant.mode = 'first'

    board.perform(:retitle)

    expect(board.rendered).to have_css('[data-testid="variant"]', text: 'first')
  end
end
