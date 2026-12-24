# AI Providers for a self-hosted OpenPocketPro library

Settings → AI Providers controls manual analyses. The shared server stores one owner's preferences. Ollama is the initial choice for conversation summaries, daily briefings, task extraction, memory extraction and assistant questions. Automatic processing, background uploads, retries, local regeneration and transcription stay on the existing private path. Local models are configured under Local AI models. Use the private IP or loopback address of an Ollama server with local weights. Manual runs check the native Ollama model details before sending text.

## Connect once from the browser computer

1. Install the updated server with its dependencies. Use HTTPS to your own instance. Keep the existing single worker, private data volume, and protected backups. The [open-source flow](https://developers.openai.com/siwc/token-sharing-open-source) applies to a user-run instance. Check [partner eligibility](https://openai.com/form/sign-in-with-chatgpt-interest/) before offering a remotely hosted service.
2. On your Mac, open Terminal and change to the project root first. For this checkout, run the first command below from any directory. Then create a Python 3.12 environment with the helper dependencies, including HTTPX support for SOCKS proxies.

   ```sh
   cd ~/Documents/Projects/Pocket/OpenPocketPro
   python3.12 -m venv .venv-chatgpt
   .venv-chatgpt/bin/python -m pip install 'PyJWT[crypto]==2.12.1' 'httpx[socks]==0.28.1'
   ```

3. In Settings → AI Providers, select **Continue with ChatGPT**. On your Mac run the command below with your own HTTPS origin. The helper asks privately for the single-use code displayed in Settings. A code expires in 15 minutes. Never paste codes or tokens into a chat.

   ```sh
   .venv-chatgpt/bin/python -m lab.connect_chatgpt --open --server https://pocket.tinzia.com
   ```

4. Use the browser that opens on that Mac. The printed loopback link is temporary and works only while the helper is listening. Do not bookmark it. Verify the OpenAI domain and the OpenPocketPro registration. Choose the intended account and workspace, then review and approve plan access. OpenPocketPro uses dynamic registration, a stable host UUID, PKCE, state and nonce. It verifies the signed identity and plan grant. It never reads Codex or PrintPort credentials. Wait for **Sign-in verified**. If the exchange fails, the helper keeps only the newly issued public client ID for retry and discards the single-use code. A local-only connection still needs the transfer step.
5. The [VM flow](https://developers.openai.com/siwc/token-sharing-open-source/self-hosted-vms) uses separate Mac and server host IDs. The helper transfers the verified session over HTTPS to the paired host. After the server confirms, the helper removes its local token file. The server keeps a protected session under `POCKET_DATA/chatgpt` and serializes rotating refreshes. Keep this directory private and exclude it from shared exports. Only this server should refresh the transferred session. If the helper already holds a new local session, use `--transfer` with the same folder and a fresh pairing code before the ID token expires. Reauthorize if expired.
6. Choose **Check connection** and **Refresh available models**. Use [Manage usage](https://chatgpt.com/settings/usage) to disable credit use and set this app's usage limit below 100%. The [personal plan policy](https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites) explains how to block credit use. The app relies on the owner's confirmation of that setting, which is not available through the model catalog. If unsure, leave ChatGPT disabled.
7. Choose an available model and run the synthetic test. It sends only the fixed public example in `lab/calibration.py`. Review its output and time. A complete structured response is required before selecting ChatGPT for any task. The app stops on usage limits. Review usage and repeat the synthetic check to resume. There is no paid API key path or automatic retry.
8. Disconnect clears local access, resets the choices and requests revocation. Check ChatGPT Settings if revocation was not confirmed. A subsequent sign-in uses the saved client ID and checks the same verified account. Disconnect does not delete the registered client.

## Review every request

In a conversation choose **Analyze with AI provider** to preview a summary, tasks, memories or an answer to a question. On Today choose **Review daily briefing with AI** to preview the day's completed summaries. The preview names the provider and model and shows the exact source text. No audio, voice samples, additional contact metadata, hidden conversation history or recording identifiers go to ChatGPT. Text can contain personal details. Cancel if you do not want to share any part of it.

Only **Send this text to ChatGPT once** authorizes an external request. A five-minute, session-bound, one-use ticket covers the source, text, task, provider and model. The server reconstructs the preview on submission and rejects changes. It uses the public Responses API with streaming and response storage disabled. External processing does not guarantee zero provider retention. Results are review-only and do not overwrite canonical summaries, memories, follow-ups, transcripts or original audio.

Run `python -m lab.provider_smoke` and `python -m lab.smoke` against disposable data. These checks simulate the inference service. A live synthetic request and an installed client test are separate acceptance steps.
