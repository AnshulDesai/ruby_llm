# frozen_string_literal: true

require 'json'
require 'open3'

$stdout.sync = true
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

    send_frame(id: id, result: { protocolVersion: 1 })
  when 'session/new'
    server = params['mcpServers'].first
    send_frame(id: id, result: { sessionId: session, configOptions: [{ id: 'engine', category: 'model' }] })
  when 'session/set_config_option'
    abort unless params['configId'] == 'engine' && params['sessionId'] == session

    selected = params.fetch('value')
    send_frame(id: id, result: { configOptions: [] })
  when 'session/prompt'
    abort unless params.fetch('sessionId') == session

    history = JSON.parse(params['prompt'].first.fetch('text').split("\n", 2).last)
    text = history.last.fetch('content')
    case text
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
      sleep 30
    end
    [selected, " #{history.size} #{text}"].each do |part|
      update = { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: part } }
      send_frame(method: 'session/update', params: { sessionId: session, update: update })
    end
    send_frame(id: id, result: { stopReason: 'end_turn' })
  end
end
