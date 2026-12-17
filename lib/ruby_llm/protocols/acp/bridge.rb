# frozen_string_literal: true

require 'socket'
require 'rbconfig'
require 'securerandom'

module RubyLLM
  module Protocols
    class ACP
      # Advertise Ruby tools as an MCP server for this one step. The helper
      # cannot execute them. It hands a request back to Chat's tool loop.
      class Bridge # :nodoc: all
        def initialize(dir, tools)
          @tools = tools
          return if tools.empty?

          @socket = UNIXServer.new(File.join(dir, 'tools.sock'))
          @schema = File.join(dir, 'tools.json')
          File.write(@schema, JSON.generate(tools))
        end

        def servers
          return [] unless @socket

          [{ name: 'rubyllm', command: RbConfig.ruby, args: ['-e', SERVER, @schema, @socket.path], env: [] }]
        end

        def pending?(output)
          @socket && IO.select([@socket, output]).first.include?(@socket)
        end

        def call
          socket = @socket.accept
          request = JSON.parse(socket.readline(Session::LIMIT))
          name = request.fetch('name')
          args = request.fetch('arguments', {})
          raise Error, 'Invalid ACP tool request' unless @tools.any? { |tool| tool[:name] == name } && args.is_a?(Hash)

          ToolCall.new(id: "call_#{SecureRandom.hex(12)}", name: name, arguments: args)
        ensure
          socket&.close
        end

        def close
          @socket&.close
        end

        SERVER = <<~SCRIPT
          require 'socket'
          require 'json'
          STDOUT.sync = true
          tools = JSON.parse(File.read(ARGV[0]))
          STDIN.each_line do |line|
            message = JSON.parse(line)
            next unless message.key?('id')
            result = case message['method']
                     when 'initialize'
                       { protocolVersion: message.dig('params', 'protocolVersion'), capabilities: { tools: {} },
                         serverInfo: { name: 'rubyllm', version: '1' } }
                     when 'ping' then {}
                     when 'tools/list' then { tools: tools }
                     when 'tools/call'
                       UNIXSocket.open(ARGV[1]) { |s| s.puts(JSON.generate(message.fetch('params'))); s.read }
                       break
                     else
                       puts JSON.generate(jsonrpc: '2.0', id: message['id'], error: { code: -32601, message: 'Unsupported' })
                       next
                     end
            puts JSON.generate(jsonrpc: '2.0', id: message['id'], result: result)
          end
        SCRIPT
      end
    end
  end
end
