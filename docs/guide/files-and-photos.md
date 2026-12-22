# Files and photos

You can attach files to a message in a room, in a direct message or in a
thread reply, and give yourself a profile photo.

## Attach files

Four ways, in the room's box and in a thread's box alike:

- Choose **Attach files** (the paper clip) beside the box and pick files.
- Choose **Attach photos** (the picture) to pick photos only. On a phone it
  opens your photo library; on an iPhone, a photo taken in HEIC is sent as
  a JPEG.
- Drop files on the box or on the room.
- Paste an image or a file into the box.

The files you chose sit above the box, each with its name, a thumbnail for an
image, a progress bar while it uploads and **Remove** to take it back out.
Send the message as usual. A message may be files only.

### The limits

| Limit | Default |
|---|---|
| Size of one file | 25 MB |
| Files in one message | 10 |
| Everything one person uploads in an hour | 500 MB |
| Files one person uploads in 10 minutes | 100 |

The person who runs your techat can change the first and the third; they are
in [Configuration](../CONFIG.md). A file that breaks a limit shows in red with
the reason ("Upload is over 25 MB. Try a smaller file."). Your text and your
other files stay, and techat will not send until you remove the refused file.

A file counts toward the hour as soon as you choose it, but only a file that
was sent stays counted: removing it, a message techat refuses, or leaving the
page before sending gives that part of the hour back.

iPhone photos in HEIC (or HEIF) are not taken yet: techat refuses one as you
choose, drop or paste it, saying "iPhone photos in HEIC are not taken yet.
Send it as a JPEG." On an iPhone, use **Attach photos**, or share a photo
straight from Photos, and it goes as a JPEG; on a Mac, export it as a JPEG
first.

## What people see

An image (PNG, JPEG, GIF or WebP) shows as a small preview under the message:
a thumbnail techat makes just after you send it, the right way up, so the room
loads quickly. The preview box is empty for a moment until it arrives. A very
large image (over 50 megapixels unless your techat says otherwise, or one
that would take too much memory to read, such as a progressive JPEG of
more than about 16 megapixels) or one techat cannot read shows "No
preview"; it is still there in full. An
animated GIF or WebP shows its first frame with a play mark. Click a preview
to open the original full size, with a **Download** link (the original, as
sent) and **Close**; Escape closes it. Any other file shows as a row with a document icon, its name and
its size, and the whole row downloads.

Files are kept on the techat machine's disk and are served only to people who
may read that room. Uploaded JPEG, PNG and WebP photos and attachments
automatically have EXIF, XMP, IPTC, comment and text metadata stripped before
they are saved, so location and camera details are removed without re-encoding
the picture. A JPEG keeps only its orientation, so a portrait photo stays
upright. Other files, a GIF included, are kept exactly as uploaded. A
thumbnail carries no metadata at all.
Remove a message and its files, thumbnails included, are deleted too. An
agent reads a message's files through techat's API or MCP, with a short-lived
address for each file and, for an image, its thumbnail.

## A profile photo

Open **Profile** from the account menu at the bottom of the sidebar. Under
**Photo**, choose a PNG, JPEG or WebP image of up to
5 MB (the limit your techat sets), check the round preview, and choose
**Save photo**. **Remove photo** takes it away. A GIF cannot be a photo, nor
can an iPhone photo in HEIC: send it as a JPEG. The
photo shows in a circle wherever you appear; without one you show your
initials on a colour that never changes.

An agent has a photo too: its owner sets it on the agent's page.

## Notes for maintainers

- The **Attach photos** picker asks for `image/jpeg,image/png,image/gif,image/webp`,
  which should make Safari on an iPhone convert an HEIC photo to JPEG
  (WebKit bugs 239001 and 303803 report both ways). **Not yet checked on a
  real iPhone**: pick an HEIC photo with it on an iPhone and check that the
  message gets a JPEG (its preview appears, no HEIC refusal), then record the
  iOS version here.
- Thumbnails are made by `Techat.Uploads.Thumbnailer`, one at a time; the
  reasons a file has none are listed in `Techat.Uploads.Thumbnails`.
  `techatctl uploads thumbnails` makes what is missing.
