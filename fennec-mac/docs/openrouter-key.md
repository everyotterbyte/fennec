# Get an OpenRouter key for Fennec

Fennec sends your speech to several speech-to-text models and combines what
they hear with a small language model, Luna or Haiku. It reaches all of them
through [OpenRouter](https://openrouter.ai), with one key of your own.

You pay OpenRouter for what you use. The voice test costs well under a dollar,
and a dictation costs a fraction of a cent.

Rather have help? On Fennec's Key step, click **Copy a prompt for your AI
agent** and paste it to an agent that can use your browser, such as Claude in
Chrome. It walks you through these same steps and hands over to you for
paying and for creating and copying the key, so it never sees the key.

## Quick setup

Four steps, about five minutes. This is all Fennec needs.

### 1. Sign in

Go to [openrouter.ai](https://openrouter.ai) and click **Sign in**, or
**Sign up** for a new account. GitHub, Google or an email address all work.

![OpenRouter's sign-in page](images/openrouter-key/1-sign-in.png)

### 2. Add credit

Open [Credits](https://openrouter.ai/settings/credits). If the account
already has credit, skip to step 3. Otherwise click **Add credits**. $5 to $10
is plenty to start: it covers the voice test and months of dictation for most
people.

![The Credits page, with Add credits](images/openrouter-key/2-credits.png)

### 3. Create a key

Open [Keys](https://openrouter.ai/settings/keys) and click **New key**. In
**Create API key**:

- **Name:** Fennec.
- **Expiration:** No expiration, so the key keeps working.
- **Credit limit:** No limit. Or set one now: see the spend limit below.

Then click **Create**.

![Create API key, named Fennec, with no expiration](images/openrouter-key/3-create-key.png)

### 4. Paste it into Fennec

OpenRouter shows the key once, under **Your new key**. Click the copy button
next to it, go back to Fennec's Key step and press **Paste** ⌘V. Fennec checks
the key straight away and says what, if anything, is missing.

![Your new key, shown once, with its copy button](images/openrouter-key/4-new-key.png)

Fennec keeps the key in your Mac's keychain and sends it only to OpenRouter.
Don't paste it anywhere else, and if it ever leaks, delete it on the Keys page
and make a new one.

## Optional: a spend limit

A limit caps how much of your OpenRouter credit the key can spend. Set it when
you create the key, or later on the key Fennec already uses: on the Keys page,
edit the Fennec key from the ⋮ menu at the end of its row. Under **Key
limit**, set **Credit limit** to one of the amounts, or to **Custom amount**,
for example 10. **Reset limit every…** can then renew it each day, week or
month. Fennec shows what is left on the key once it works.

![Key limit: a custom credit limit](images/openrouter-key/5-spend-limit.png)

## Optional: only Fennec's models

A guardrail can lock the key to the models Fennec uses, so a leaked key can't
be spent on anything else.

1. Open **Guardrails** in the sidebar and start a new guardrail. Choose
   **Model & provider access** and click **Continue**.

   ![Choose a guardrail type: Model & provider access](images/openrouter-key/6-guardrail-type.png)

2. Name it Fennec.
3. Under **Access policy**, set **Restriction Mode** to **Only Allow...**.
4. Under **Allowed Models**, click **Add model** and add Luna
   (`openai/gpt-6-luna`), Haiku (`anthropic/claude-haiku-5.5`) and the speech
   models below. Add all of them, so the voice test can find the ones that
   hear you best. Then click **Continue**, and **Confirm & Save** if asked.

   ![Only Allow, with Fennec's models](images/openrouter-key/7-guardrail-models.png)

5. On **Assign**, click **+ Add**, choose your Fennec key, and click **Create
   guardrail**.

**Only Allow...** also blocks every model added later. When a Fennec update
adds a speech model, add it to this guardrail too: Fennec leaves out the
models the key can't use.

The speech models: `cohere/transcribe-2`, `cohere/transcribe-2-nano`,
`qwen/qwen-audio-3.1-asr-flash`, `microsoft/mai-transcribe-2.5`,
`x-ai/grok-stt-2.0`, `nvidia/nemotron-3.5-transcribe`,
`mistralai/voxtral-small-transcribe-3-0`,
`mistralai/voxtral-mini-transcribe-3-0`, `assemblyai/universal-3-6-pro`,
`elevenlabs/scribe-v2`, `elevenlabs/scribe-v2-medical`,
`google/gemini-3.5-transcribe`, `fish-audio/transcribe-1-pro`,
`assemblyai/universal-3-5-pro`, `meta/muse-voice-transcribe-1.0`,
`microsoft/mai-transcribe-2`,
`nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b`,
`mistralai/voxtral-small-24b-2507-stt`, `mistralai/voxtral-mini-3b-2507`,
`qwen/qwen3-asr-1.7b`, `qwen/qwen3-asr-0.6b`, `openai/gpt-transcribe`,
`fish-audio/transcribe-1`, `deepgram/nova-3`,
`microsoft/mai-transcribe-1.5`, `nvidia/parakeet-tdt-0.6b-v3`,
`mistralai/voxtral-mini-transcribe`, `google/chirp-3`,
`openai/gpt-4o-mini-transcribe`, `openai/whisper-large-v3`,
`openai/whisper-large-v3-turbo`, `openai/whisper-1`,
`openai/gpt-4o-transcribe`.

## If the check fails

| Fennec says | What to do |
| --- | --- |
| OpenRouter didn't accept this key. | Paste the whole key again, from `sk-or-v1-` to the end, or a new one. Fennec checks it as soon as it changes. |
| This key has no credit left. | The key's own credit limit, or a budget on its guardrail, is used up. Raise it (see the spend limit above), or set it to **No limit**. |
| This key can't use Luna or Haiku. | Add them to the key's guardrail, or check [Privacy](https://openrouter.ai/settings/privacy) for a data policy that blocks them. |
| This key can't use any speech models. | Add the speech models to the key's guardrail, or check [Privacy](https://openrouter.ai/settings/privacy). |
| Can't reach OpenRouter. | Check your internet connection. |

After fixing any of the last four, click **Check again**.
