# OpenPocketPro release notes

These versions cover the server, web app and iPhone app. The bundled Pocket Libre command line keeps its own
version and [changelog](../CHANGELOG.md).

## 1.0.0

The first stable release: a private library for one owner's Pocket recordings.

### Included

* **Recording transfer.** The iPhone app or the Mac gateway collects recordings from Pocket. Each upload is checked
  against its SHA-256 before it is acknowledged, and the iPhone keeps its copy until the stored audio is verified.
* **Transcripts and summaries.** Your own private servers transcribe, identify speakers and summarize. Nothing falls
  back to a hosted provider.
* **Library.** Daily journal, tasks, memories, people and search, on the web and iPhone. The iPhone keeps an
  encrypted copy of recent conversations for offline reading.
* **Safe changes.** Deleted recordings can be restored. An edit made from an out-of-date screen is refused.
* **Assistants.** Claude and ChatGPT can each be allowed to look up summaries, tasks and people. Access is read-only,
  off until you connect it, and never includes transcripts or audio.

### Known limits

* Syncing while the iPhone is locked has not been confirmed. Open the app to finish a sync.
* An iPhone app signed with a free Apple account stops opening after seven days unless it is signed again.
* One owner account per server.
* The Docker image has not been tested for this release. The live server uses the systemd installation.
