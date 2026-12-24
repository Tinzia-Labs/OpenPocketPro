# OpenPocketPro design system

The canonical palette, scale and section order are in [tokens.json](../lab/static/tokens.json).
Read the same object from the authenticated `GET /api/system` response at `design`.
Version 1 uses sRGB. A client can bundle the file for use before sign-in.

## Colors

| Role | Light | Dark | Use |
| --- | --- | --- | --- |
| bg | #F3F6FA | #0B1221 | Window |
| surface | #FFFFFF | #141F33 | Cards, navigation, forms |
| lift | #EAF0F6 | #1C2B42 | Grouped controls |
| ink | #142139 | #EDF4FF | Primary text |
| muted | #50617A | #ADBED4 | Secondary text |
| line | #DBE3ED | #2A3953 | Internal separators |
| accent | #006C60 | #65E6C9 | Links, active states, primary actions |
| tint | #DCF6EF | #133C40 | Selected backgrounds, audio badges |
| warn / warnbg | #944A13 / #FFF2DF | #FFC586 / #412E24 | Problems requiring attention |
| violet | #6453AD | #BBB0FF | Secondary audio accents |

The fixed brand colors are midnight #101C32 and mint #65E6C9. Use mint on
midnight or midnight on mint. Use the theme-specific accent on ordinary
surfaces. The app mark combines a pocket outline with three waveform strokes.
The illustrated wave on the briefing card is decorative. Only Studio's
playback waveform represents audio samples.

## Layout and type

Use the native system sans-serif. Page titles are approximately 32 points,
section headings 20, body 16, and captions 13. Use semibold for labels,
regular for explanations, and tabular digits for elapsed time. On iOS map
these to Dynamic Type styles and allow stacks to wrap. Avoid fixed-height
text containers at accessibility sizes.

Use 4, 8, 12, 16, 20, 24, 32 and 40 spacing units. A control has a 12-unit
corner radius, grouped cards 20 and the briefing 24. Aim for 44-unit touch
targets or larger. Keep text labels alongside icons. Provide visible focus,
keyboard activation, and spoken labels for icon-only buttons. The web uses
an 18/100 second entrance transition and respects reduced motion.

## Interaction conventions

1. **Today** pairs the local date and greeting with a briefing, recent
   conversations, priorities, task suggestions and review counts.
2. **Journal** groups chronological items into days. Segment times always
   seek in the original audio. Bookmarks and titles are user-owned metadata.
   Keep long text inside the detail view. Put split and merge beside it.
3. **Tasks** separates open, suggested, waiting, completed and dismissed
   entries. Show a reported due date separately until the owner sets one.
4. **Memory** separates review from saved facts and work from personal views.
   A voice suggestion is a prompt to listen and confirm. Never infer a name
   from transcript words.
5. **Settings** owns setup, devices, AI, processing, Studio, appearance,
   account and privacy. Show a visible distinction between reported and
   requested gateway behavior.

Lead each page with its content. Put utilities such as Recently Deleted,
offline copies and an idle sync report after it. Move sync up only when it
needs attention. Show at most three actions beside a conversation title and
put the rest under **More**, with Delete last. Label evidence with its time in
the recording. Write dates as Today, Yesterday, Tomorrow or a short date and
times in the reader's format. Speaker colors only help tell voices apart, so
always show the name. Offer Accept and Dismiss as visible buttons, never only
as a swipe.

Use bottom tabs under 781 CSS pixels and a fixed navigation rail above.
From 1060 pixels, Today, Journal, Tasks and Memory can use a contextual
third region. On smaller screens the context follows the main content.
Show search and a compact device indicator on every signed-in page.
Command-K or Control-K opens global search. Alt-1 through Alt-5 switch sections.

Use system, light and dark appearance. Save the owner's choice on the
server. A local appearance hint avoids a flash at launch. Never persist
transcripts or API responses in the web service worker. Loading, empty,
offline and failure states must have distinct messages. Show unknown values
as unreported. Avoid guessed percentages and invented model output.
