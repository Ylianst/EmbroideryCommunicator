# Release notes

## Next release

### New: Remote Control Embroidery

A new tab sews an EXP or PES design straight from the computer. The design can
be rotated and resized over an outline of the large, medium or small hoop. The
machine sews each thread without stopping, and waits for the thread to be
changed before the next one.

**This needs new firmware in the sewing machine.**

| Sewing machine firmware | Remote Control Embroidery |
| --- | --- |
| 5.04 | Recommended. Whole designs have been sewn with it. |
| 5.03 | May work, but a byte lost between the machine and the embroidery module can end the job part way through a design. |
| 5.02 | Not recommended. It stops about every 40 stitches and waits for the reverse button. |
| Earlier | Not supported. |

The rest of the application works with the same firmware as before.

It also needs:

- A direct serial connection. It does not work through a relay.
- The presser foot down before sewing starts. The tab shows a warning while the
  machine waits for it. Then hold the reverse button until the machine sews.

It has been tested on one machine, an Artista 180 with a V1.48 embroidery
module.
