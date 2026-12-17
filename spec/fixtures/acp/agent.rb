# frozen_string_literal: true

require 'json'
require 'open3'

$stdout.sync = true
Thread.new do
  sleep 8
  exit! 1
end
session = 'fixture-session'
selected = 'default'
server = nil

def send_frame(**fields)
  $stdout.write(JSON.generate(fields.merge(jsonrpc: '2.0')), "\n")
end

def invoke_tool(server)
  Open3.popen2(server.fetch('command'), *server.fetch('args')) do |input, output, _child|
    input.puts JSON.generate(jsonrpc: '2.0', id: 1, method: 'tools/list')
    tool = JSON.parse(output.readline).dig('result', 'tools').first
    input.puts JSON.generate(jsonrpc: '2.0', id: 2, method: 'tools/call',
                             params: { name: tool.fetch('name'), arguments: { city: 'Paris' } })
    output.read
  end
end

$stdin.each_line do |line|
  frame = JSON.parse(line)
  params = frame.fetch('params')
  id = frame.fetch('id')
  case frame['method']
  when 'initialize'
    abort unless params['protocolVersion'] == 1 && params['clientCapabilities'].empty?

    send_frame(id: id, result: { protocolVersion: ARGV.first == 'wrong-version' ? 2 : 1 })
  when 'session/new'
    abort unless Process.getpgrp == Process.pid && !ENV.key?('USER')
    session = '' if ARGV.first == 'missing-session'
    server = params['mcpServers'].first
    invoke_tool(server) if ARGV.first == 'early'
    send_frame(id: id, result: { sessionId: session, configOptions: [{ id: 'engine', category: 'model' }] })
  when 'session/set_config_option'
    abort unless params['configId'] == 'engine' && params['sessionId'] == session

    selected = params.fetch('value')
    abort if selected == 'default'
    send_frame(id: id, result: { configOptions: [] })
  when 'session/prompt'
    abort unless params.fetch('sessionId') == session

    case ARGV.first
    when 'bad-version' then puts JSON.generate(jsonrpc: '1.0', id: id, result: {})
    when 'both' then send_frame(id: id, result: { stopReason: 'end_turn' }, error: { code: 123 })
    when 'malformed' then puts 'invalid'
    when 'disconnect' then exit
    when 'wrong-id' then send_frame(id: id + 1, result: {})
    when 'refusal' then send_frame(id: id, error: { code: -32_602, message: 'private' })
    when 'empty' then send_frame(id: id, result: { stopReason: 'end_turn' })
    when 'cancelled' then send_frame(id: id, result: { stopReason: 'cancelled' })
    when 'invalid-text' then selected = 123
    end

    history = JSON.parse(params['prompt'].first.fetch('text').split("\n", 2).last)
    abort if history.any? { |message| message.key?('tool_calls') && !message['tool_calls'].is_a?(Array) }

    text = history.last.fetch('content')
    case text
    when 'events'
      extra = { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'ignore' } }
      send_frame(method: 'session/update', params: { sessionId: 'other', update: extra })
      send_frame(method: 'other', params: { sessionId: session, update: extra })
      thought = extra.merge(sessionUpdate: 'agent_thought_chunk')
      send_frame(method: 'session/update', params: { sessionId: session, update: thought })
      send_frame(id: 88, method: 'fs/read_text_file', params: {})
      abort unless JSON.parse($stdin.readline).dig('error', 'code') == -32_601
    when 'auth'
      send_frame(id: id, error: { code: -32_000, message: 'private error' })
      next
    when 'permission'
      send_frame(id: 99, method: 'session/request_permission', params: {})
      abort unless JSON.parse($stdin.readline).dig('result', 'outcome', 'outcome') == 'cancelled'
    when 'lookup'
      invoke_tool(server)
      next
    when 'timeout'
      sleep 3
    end
    [selected, " #{history.size} #{text}"].each do |part|
      update = { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: part } }
      send_frame(method: 'session/update', params: { sessionId: session, update: update })
    end
    send_frame(id: id, result: { stopReason: 'end_turn' })
  end
end
