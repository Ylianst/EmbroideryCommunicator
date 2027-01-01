# Release notes

## Next version

### Embroidery: VP3 and XXX files

Remote Control Embroidery now adds, and saves, Husqvarna Viking and Pfaff VP3 files
and Singer XXX files, and the **Text** tab saves them. Both keep the colours of the
threads, and a VP3 also their names.

- Where the hoop only travels a short way, a VP3 doesn't say so. It is shown and
  sewn as a stitch.
- Some designs with more than 15 threads come as two XXX files. Each ends with two
  stitches at opposite corners of the whole design, which are left out here: they
  would lay a thread across it. So the two parts don't line up by themselves. If
  there is another format with the design in one piece, use that.
- XXX files are saved in one piece, however many threads there are. No file seen
  from elsewhere has more than 15, so a Singer machine may not take one that does.

## v0.0.14

### Firmware: V5.12

**Firmware > Burn v5.12 Application Firmware** installs a newer version, as for the
earlier ones. Both of these work on a real machine:

- **An embroidery module with V3.01 firmware** is shown properly on the sewing
  machine. With the V5 versions before this one the pictures of its designs, and
  of those on its PC card, came out in strips, and the machine stopped.
- **The computer gets the embroidery module** while the machine shows its sewing
  stitches too, except while it is sewing. Before, the embroidery button had to be
  pressed first.

### Downloading the embroidery module's firmware at 19200 baud

- Downloading the firmware of the embroidery module failed with "Command timeout"
  when the connection was at 19200 baud. The sewing machine takes the module's
  bytes in faster than it can pass them on at that rate, and loses some. The
  program now goes to 57600 baud for the download and back again afterwards. This
  works on a real machine. In older versions, choose 57600 or 115200 baud before
  the download.

### An embroidery module that is there, but "Not Attached"

- While the sewing machine shows its sewing stitches it has put the embroidery
  module away, and gives the computer no access to it. Its firmware has always
  done so. The program said "Not Attached", as if there were no module. It now says
  to press the embroidery button on the machine and connect again. It can tell on
  machines with V3.01 or V5 firmware.

## v0.0.13

### Self-update on Linux

- On an ARM computer the program updates itself to the ARM build again. **Do this
  one by hand**: v0.0.12 and older are offered the build for ordinary PCs, which
  doesn't run there, so download the ARM package from the release page instead.
- On ordinary PCs (x64) the update offered was the ARM build, up to v0.0.12. That
  was put right on the update site, and updating works from there. If an update
  has already left the program unable to start, install the x64 package by hand.

## v0.0.12

### Firmware: V5.10 and V5.11

**Firmware > Burn v5.11 Application Firmware** and **Burn v5.10 Application
Firmware** install two newer versions, as for the earlier ones.

- **V5.10** keeps the sewing machine's display from fading while it embroiders for
  Remote Control Embroidery. The running motor disturbed the measurement that the
  contrast goes by. The display no longer dims on a real machine.
- **V5.11** has that too, and shows "Under external control via the xystitch
  protocol" on the machine during the embroidery, instead of an empty hoop and
  buttons that did nothing. "menu" still stops it. Afterwards the embroidery menu
  comes back. This has been tested with a simulated machine, and not yet on a real
  one.

## v0.0.11

### Text: lettering made into stitches

The new **Text** tab turns text into embroidery. It has a font, a size, bold,
italic, underline and alignment, which can be different for every letter or line,
and shows the text in the outline of the hoop it is for. Lines wrap to the width
of the hoop, and under the text is how big it will be, and what does not fit.

**Render** makes the stitches, a line round each letter, an open zig-zag along it
and a dense satin on top, and shows them, with how long they will take and a
button to watch them being sewn. From there:

- **Send to embroidery hoop** puts them in the hoop of the Remote Control
  Embroidery tab, as adding a file with them does. The text stays in its tab, so
  it can be changed and sent again. It can't be done while the machine is sewing.
- **Save as** writes them to a file.

The fonts are those of the computer and eleven that come with the program, which
are all free to use; in a browser there are only those. Japanese and other letters
that the font chosen lacks are taken from Noto Sans JP, and a letter that no font
has is named under the text and not sewn. The program remembers the text, and
**Open text** and **Save text** keep it in a file of its own, which the Embroidery
Font Converter can open too, and the other way round.

**Lines** makes the text go down in columns instead of across, for Japanese and for
western text. Western letters can stand one under the other, or lie on their side
as they do among Japanese. Columns can go from right to left, as in Japanese, or
from left to right. Brackets, the long vowel mark, small kana, commas and full
stops take the shapes that the font has for columns. In columns the text wraps to
the height of the hoop, the alignment is to the top, middle or bottom, and the
jumps can go to the left or the right of the text instead of above or below.

**Jumps** chooses which way the thread goes from one letter to the next. Straight
to the next letter, as at first, it can be short, or end up under other stitches.
**Above the text** and **Below the text** take it to a point 5 mm from the letters,
nearer between lines, make one stitch there and go on, so that it is easy to cut.
Each letter then begins and ends on that side. The design is that much taller, as
the size under the text says. Jumps inside a letter, as to the dot of an i or
between the parts of a Japanese character, still go straight.

Lettering from this tab has been sewn, both across and in columns, with the jumps
beside it. There are pictures of Japanese in a column [as it was sewn](machino.jpg)
and [with the jumps cut](machino_clipped.jpg), and of western letters
[as they were sewn](v5.09.jpg) and [with the jumps cut](v5.09_clipped.jpg).

### Embroidery: DST and JEF files

Remote Control Embroidery now adds, and saves, Tajima DST and Janome JEF files as
well as PES and EXP. A DST file has no colors, so its threads get the colors that
those of an EXP file do. A JEF file has Janome's own thread numbers: they are
shown in Janome's colors, and saving picks the Janome thread most like each one.
Files saved in these formats have not been tried in other programs or machines.

### Going back to the V3.01 firmware

**Firmware > Burn v3.01 Application Firmware** installs Bernina's own V3.01, for
going back from V5. It works as for the V5 versions, takes as long, and needs a
machine with V3 or V5 firmware. The machine's settings stay as they are.

It is the English V3.01. A machine that had another V3 version or language before
V5 does not get that one back.

With V3.01 there is no Remote Control Embroidery, hoop guard time or speed limits,
and an embroidery module with 1.xx firmware does not work. V5 can be installed
again afterwards.

This has been tested with a simulated machine that had V5.09, and not yet on a real
one.

### Downloading an alphabet

An alphabet on a PC card, or in the module's memory, can now be downloaded. The
program used to say that it has no stitches to download, because the module does
not load one as it does a design. **Download** now reads the alphabet as it is
stored and saves it in a file ending in `.bin`. Nothing reads these files yet.
They are for working out the format.

An alphabet is much bigger than most designs, 130 to 170 KB, and takes a minute or
two. The status line shows how far it has got.

This has been tested in a simulator with the contents of a real card, and not yet
on a real machine.

### Machine Settings: two limits for thread that breaks, with the V5.09 firmware

**Machine Settings > Motor** has two more settings, for embroidery sent from this
program. They need the V5.09 application firmware.

- **Top sewing speed**, from 30% to 100%, takes only the top off the speed. The
  motor speed makes every stitch slower; with this, stitches that are slower than
  that anyway, because they are longer, keep their speed.
- **Hoop at full speed up to**, from 2 to 12 mm. The hoop makes longer moves at
  half speed, with the needle up and the thread let go, as it always has over
  12 mm. The embroidery module has only these two speeds, so there is no
  percentage to set. The needle stops for each such move, so wide satin stitches
  take much longer if the setting is less than their width.

V5.09 also puts something right in moves over 12 mm. The thread was held again
about 45 ms before the hoop had stopped, so that the last 2 mm pulled on it. Now
it is held once the hoop stands still.

This has been tested on a real machine with V5.09.

### Embroidery: designs are sent faster, with the V5.09 firmware

The machine needs a whole thread before it starts to sew it, and a long one took
a while to send. With the V5.09 application firmware, which **Firmware > Burn
v5.09 Application Firmware** installs, the stitches are sent packed, in about a
fifth of the time: 4,000 stitches took 3 seconds and not 15. Nothing has to be
set. The program finds out what the machine can do, and sends designs to older
firmware as before. The progress bar still moves every few seconds while the
machine sews.

This has been tested on a real machine with V5.09.

### PC Card: the tab is there without a card

The **PC Card** tab is now shown whenever an embroidery module is attached. It
used to need a card in the slot when the program connected, so a card put in
later could not be read without connecting again. Put the card in and press the
refresh button beside the title of the tab.

## v0.0.10

### Machine Settings: the hoop guard time

**Machine Settings > Hoop Guard Time** makes the machine wait longer on each
side of every hoop move when it embroiders a design sent from this program:
after the needle has come out of the cloth and before the hoop moves, and after
the hoop has stopped and before the needle goes back in. It is for designs that
pull or break needles. Each can be made up to 50 ms longer, in steps of 5, and
not shorter than the machine's own; **Reset** puts both back to that. The
machine sews more slowly to make room, so designs take longer: one test design
took 79 s with 20 ms more on each side, where it took 56 s without.

The machine has to have the V5.07 application firmware, which **Firmware > Burn
v5.07 Application Firmware** installs as it does the earlier ones; with an older
one the dialog says so and **Apply** stays gray. Like the other settings it
needs a direct serial connection. Burning V5.07 and the guard times have both
been tested on a real machine, and they work.

### Machine Settings: the motor speed, the beeper, the light and the Welcome screen

**Machine Settings > Motor** sets the sewing machine's top speed as the motor
screen of its setup menu does: arrows that move it in tens from 100 to full
speed, which is 880 on the machines seen so far, and **Reset** to put it back to
full. The machine takes a change at once.

**Machine Settings > General** has the rest of the setup menu's simple settings:
for each thing the machine beeps for, whether it does and how many times; the
sewing light; and the Welcome screen. The beeper takes a change at once, and the
light and the Welcome screen the next time the machine is switched on.

Both read the setting from the machine when they open, and **Apply** stays gray
until they have; it writes back only what was changed, and reads it back to make
sure. Like the tension, they need a direct serial connection to an Artista with
NMMV firmware, are best applied while the machine is not sewing, and have been
tried in a simulator, not yet on a real machine.

### Machine Settings: the upper thread tension

**Machine Settings > Tension Setting** shows the sewing machine's upper thread
tension as the tension screen of its setup menu does: a bar from −2 to +2 in
quarters, arrows to move it and **Reset** to put it back in the middle. It is
read from the machine when the dialog opens. **Apply** writes it into the
machine's flash, where the machine keeps it when it is switched off, and is gray
unless a machine is connected.

The setting is added to the tension of every stitch, + being more. It needs a
direct serial connection to an Artista with NMMV firmware, and is best applied
while the machine is not sewing. It has been tried in a simulator, not yet on a
real machine.

### Remote Control Embroidery: the colors in the file

A PES design is drawn in the hoop in the colors its file gives the threads.
Designs without any, such as EXP, are drawn in blue, red, green and so on, as
before.

The **Fabric** button chooses the color inside the hoop, to see what a design
looks like on it. White and very pale threads need one that is darker. It is only
for looking at: it is not saved with the design, and is white again the next time
the application starts.

### Remote Control Embroidery: editing the colors

The button with the red, green and blue dots next to a design in the list opens
its threads, from the first sewn to the last, each with the color it is drawn in,
its number in Brother's palette and its name.

- Typing a number from 1 to 64 also sets the color, and the name unless the
  thread has one of its own.
- Clicking the color opens a color picker. The number becomes the one in the
  palette closest to the color chosen.
- The names are shown when the machine waits for a thread.
- **Save as** PES keeps the numbers. It does not keep the names, or a color that
  is not in the palette. EXP has no room for any of them.

### Remote Control Embroidery: Reset, and the buttons down the left

The small buttons for moving, turning and sizing a design are now three to a row
down the left, beside the list, so that the hoop has the height of the window. The
four arrows are around an empty middle, each on the side it moves to. In a window
too low for all of them, they scroll.

**Reset**, with a house on it, puts the selected design back as it was added: in
the middle of the hoop, not rotated, at 100%. Its colors and **Density** stay as
they are.

### Remote Control Embroidery: pausing

**Pause**, next to **Stop**, makes the machine stand still with the needle up
once it has finished the stitch it is making. The button then says **Unpause**.
After pressing that, hold the reverse button on the machine until it sews: the
machine does not let its motor be started any other way.

This needs sewing machine firmware 5.05. With older firmware the button stays
gray. It has been tested on one real machine, an Artista 180.

### Remote Control Embroidery: going on from another stitch

For when the thread has broken, or anything else has to be sewn again. While the
job is paused a crosshair in the hoop shows where the needle is, and four more
buttons appear: **Fwd10**, **Fwd**, **Bk** and **Bk10** go forward or back by ten
stitches or one. The hoop on the machine moves along, so the place can be found
on the fabric too.

The number of the stitch can also be typed over, followed by Enter. The stitches
count from 1 through all the designs in the list and all their colors, and the
list shows the design the stitch is in.

**Unpause** then sews from that stitch on, beginning with the stitch shown. If
nothing was moved, it goes on with the next one as before. The machine asks for
the thread if the stitch is in another color than the last one sewn.

**Start From** opens a new session already paused at the first stitch, to choose
where to begin. The presser foot has to be up for it, as for **Embroider**.

All of this needs sewing machine firmware 5.06. It has been tested on one real
machine, an Artista 180.

### Burning the V5.06 and V5.05 application firmware

**Firmware > Burn v5.06 Application Firmware** installs the firmware that going on
from another stitch needs, and **Burn v5.05 Application Firmware** the one that
pausing needs, in the same way as V5.04, which is still in the menu. The machine
must have V3 or V5 firmware already. Both have been used on one real machine, an
Artista 180, including an upgrade from V3 to V5.

### Fixed

- A message from the machine, such as the one asking for a change of thread,
  could be lost if it was still coming in when the application looked for
  **Stop**.

## v0.0.9

### New: Remote Control Embroidery

A new tab sews PES and EXP designs straight from the computer. Several can be
put in the hoop at once. They are sewn in the order of the list beside the hoop,
which can be changed by dragging. The one selected in the list can be moved,
rotated and resized over an outline of the large, medium or small hoop.

**Save as** writes everything in the hoop as one PES or EXP file, sewn in the
same order. A PES keeps the thread colours. EXP has no room for them.

The machine sews each thread without stopping, and waits for the thread to be
changed before the next one. It also waits between one design and the next, even
if both use the same thread.

The buttons resize a design in steps of 10%. For a more exact size, type a
number from 1 to 400 into the **Scale** box and press Enter. It can have two
digits after the decimal point.

Resizing a design moves its stitches apart or together. The **Density** button
(Density Fix) adds or removes stitches in the selected design instead, so that
satin, fills and lines are as dense as they were at 100%. It stays on while the
size is changed. Press it again for plain scaling.

- A satin stitch still goes all the way across, so it gets longer as the design
  gets larger. It is not split.
- A resized design has been sewn with it on a real machine, and it worked well.

The **1 color** button puts everything in the hoop into one color, the first, so
that it is sewn in one go. Press it again for the separate colors. **Save as**
saves what is shown.

- The thread is not cut between the parts. It lies across the cloth there, shown
  as thin red lines, and has to be trimmed by hand afterwards.
- The machine has room for about 15,000 stitches at a time. If there are more, it
  stops when it has sewn those and asks for the reverse button again.
- It has been used on one real machine, an Artista 180 with firmware 5.04.

**This needs new firmware in the sewing machine.**

| Sewing machine firmware | Remote Control Embroidery |
| --- | --- |
| 5.04 | Recommended. Whole designs have been sewn with it, one at a time and several in one job. |
| 5.03 | May work, but a byte lost between the machine and the embroidery module can end the job part way through a design. |
| 5.02 | Not recommended. It stops about every 40 stitches and waits for the reverse button. |
| Earlier | Not supported. |

**Firmware > Burn v5.04 Application Firmware** installs it. See below.

The rest of the application works with the same firmware as before.

It also needs:

- A direct serial connection. It does not work through a relay.
- The presser foot down before sewing starts. The tab shows a warning while the
  machine waits for it. Then hold the reverse button until the machine sews.

It has been tested on one machine, an Artista 180 with firmware 5.04 and a V1.48
embroidery module. Single designs and several designs in the hoop at once were
both sewn correctly.

### Fixed: downloading from the PC Card

Downloading always gave "Download failed" on an Artista 180 with a V1.48
embroidery module. The application asked the module whether a card was in
without the protocol reset that has to come first, and took the failed read for
an empty slot. The reset is now sent every time a module session is opened. A
design has been downloaded from the card of that machine.

**Download** could also be chosen while the thumbnails were still being read,
and then always failed. The menu is now off until the list is complete.

When a download fails, the message says at which step.

An alphabet on a card has no stitches of its own. Downloading one now says so,
instead of saving an empty file.

### New: burning the V5.04 application firmware

**Firmware > Burn v5.04 Application Firmware** downloads the firmware and writes
it to the sewing machine, which has to be switched off and on when the
application asks. It takes about 7.5 minutes and is checked at the end.

- The machine must have V3 firmware first. Later V5 firmware can be replaced
  too. Anything else is turned down before anything is written.
- It needs a direct serial connection and an Internet connection.
- If it is interrupted the machine will not start, but the burn can be repeated.

It has been used on one real machine, an Artista 180 that already had firmware
5.04, which was written again. Going from V3 to 5.04 has been tested on a
simulated machine only.
