# frozen_string_literal: true

require 'spec_helper'
require 'etc'

RSpec.describe RubyLLM::Protocols::ACP do
  let(:command) { [RbConfig.ruby, File.expand_path('../../fixtures/acp/agent.rb', __dir__)] }
  let(:context) { RubyLLM.context { |config| config.antigravity_home = Etc.getpwuid.dir } }
  let(:chat) { context.chat(provider: :antigravity, model: model_for(:gemini)) }

  {
    codex: %w[codex-acp], claude_code: %w[claude-agent-acp], antigravity: %w[agy acp],
    copilot: %w[copilot --acp --stdio]
  }.each do |agent, argv|
    it "streams through #{agent} with a model selected by its agent" do
      model_id = model_for({ antigravity: :gemini, claude_code: :anthropic }.fetch(agent, :openai))
      ctx = RubyLLM.context { |config| config.public_send("#{agent}_home=", Etc.getpwuid.dir) }
      conversation = ctx.chat(provider: agent, model: model_id)
      expect(conversation.provider.acp_command).to eq(argv)
      allow(conversation.provider).to receive(:acp_command).and_return(command)
      chunks = []
      result = conversation.ask('Hello') { |chunk| chunks << chunk.content }
      expect(chunks).to eq([model_id, ' 1 Hello'])
      expect(result.content).to eq(chunks.join)
      expect(result.finish_reason).to eq(:stop)
      expect(conversation.ask('Again').content).to eq("#{model_id} 3 Again")
    end
  end

  it 'does not let a home directory pretend to be a different OS user' do
    ctx = RubyLLM.context { |config| config.codex_home = '/tmp/other-user' }
    expect { ctx.chat(provider: :codex, model: 'default').ask('Hello') }.to raise_error(RubyLLM::ConfigurationError)
  end

  it 'rejects an ambiguous Copilot billing choice' do
    context.config.copilot_token = 'synthetic'
    context.config.copilot_home = Etc.getpwuid.dir
    expect { context.chat(provider: :copilot, model: 'default') }.to raise_error(RubyLLM::ConfigurationError)
  end

  context 'with a running agent' do
    before { allow(chat.provider).to receive(:acp_command).and_return(command) }

    it 'refuses a request for permission' do
      expect(chat.ask('permission').content).to end_with('permission')
    end

    it 'reports missing authorization without quoting the agent' do
      expect { chat.ask('auth') }.to raise_error(RubyLLM::UnauthorizedError, /Sign in/)
    end

    it 'times out an unresponsive agent' do
      chat.provider.config.request_timeout = 0.3
      expect { chat.ask('timeout') }.to raise_error(RubyLLM::ConnectionError)
    end

    it 'returns a call for RubyLLM to execute and includes the result on the next step' do
      tool = Class.new(RubyLLM::Tool) do
        def self.name = 'CityLookup'

        description 'Look up a city'
        parameter :city, description: 'City name'

        def execute(city:) = "Found #{city}"
      end
      expect(chat.with_tools(tool).ask('lookup').content).to include('Found Paris')
      expect(chat.messages.map(&:role)).to eq(%i[user assistant tool assistant])
    end

    it 'leaves protected calls pending with RubyLLM' do
      tool = Class.new(RubyLLM::Tool) do
        def self.name = 'ProtectedLookup'

        description 'Look up a city'
        parameter :city, description: 'City name'
        requires_approval

        def execute(**) = raise('unapproved execution')
      end
      chat.with_tools(tool).ask('lookup')
      expect(chat.pending_questions.sole).to be_approval
    end
  end
end
