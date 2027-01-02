# DGX Spark

A self-hosted AI platform on NVIDIA DGX Spark for local LLM inference, personal AI agents, and development automation.

## Hardware

| Component               | Specification               |
| ----------------------- | --------------------------- |
| System                  | NVIDIA DGX Spark            |
| Superchip               | NVIDIA GB10 Grace Blackwell |
| CPU                     | 20-core ARM64 (aarch64)     |
| GPU                     | NVIDIA Blackwell            |
| CUDA Compute Capability | 12.1 (sm_121)               |
| Unified Memory          | 128 GB LPDDR5X              |
| Memory Bandwidth        | 273 GB/s                    |
| Storage                 | 4 TB NVMe SSD               |
| OS                      | NVIDIA DGX OS               |

## Infrastructure

| Tool                     | Role                                     |
| ------------------------ | ---------------------------------------- |
| Ansible                  | System provisioning and configuration    |
| Docker Compose           | Application deployment and orchestration |
| SOPS + age               | Secrets management                       |
| Remote Desktop Commander | Remote command execution                 |     |

## Services

| Service         | Description                            | Status  |
| --------------- | -------------------------------------- | ------- |
| Tailscale       | Remote access                          |         |
| vLLM            | Local LLM inference                    |         |
| LiteLLM         | LLM API gateway and routing            |         |
| PostgreSQL      | Database for LiteLLM                   |         |
| Open WebUI      | Chat interface                         |         |
| Yomi            | Messaging integration                  |         |
| SearXNG         | Advanced web search                    |         |
| Docling         | Document parsing and OCR               |         |
| faster-whisper  | Speech-to-text transcription           |         |
| OpenCode        | AI-assisted coding                     |         |
| Hermes Agent    | Personal AI assistant                  | Planned |
| NVIDIA NemoClaw | AI agent sandboxing and access control | Planned |

## Model

The initial deployment will use a single model, [**Muse Glimmer 1.5 30B NVFP4**](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-NVFP4), for chat, coding, summarization, and multi-step agent tasks.

## Setup

```sh
# Install requirements
bash script/bootstrap.sh

# Set up Tailscale
bash script/secrets.sh set-tailscale
bash script/secrets.sh run-tailscale

# Set up Docker Compose
(cd ansible && ansible-playbook site.yaml --tags docker_compose -K)

# Install ChatGPT Desktop and the Yomi MCP server
(cd ansible && ansible-playbook site.yaml --tags chatgpt,yomi -K)

# Start vLLM
docker compose up -d vllm
```

Run Ansible as your regular desktop user. Launch `chatgpt` and sign in, then run `~/.local/bin/yomi login` to authorize LINE. Yomi uses a private Node.js 24 runtime and requires separate registration in your MCP client. [Yomi](https://github.com/RikaiDev/yomi) is an unofficial LINE client and may put your account at risk.

## Roadmap

| Phase | Focus                             | Components                                                               | Status  |
| ----- | --------------------------------- | ------------------------------------------------------------------------ | ------- |
| 1     | Infrastructure                    | Ansible, Docker Compose, SOPS + age, Remote Desktop Commander, Tailscale |         |
| 2     | Local inference                   | vLLM                                                                     |         |
| 3     | API management                    | LiteLLM, PostgreSQL                                                      |         |
| 4     | Chat UI                           | Open WebUI                                                               |         |
| 5     | Advanced skills                   | Beeper, SearXNG, Docling, faster-whisper, OpenCode                       |         |
| 6     | Personal AI agents and sandboxing | Hermes Agent, NVIDIA NemoClaw                                            | Planned |
