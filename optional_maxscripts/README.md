# Which script do I run?

## Unfold_UV.ms

That one. Everything else in this folder is history, kept so older notes and
release documents still resolve.

The name has no version in it on purpose. Version-stamped filenames are why it
stopped being obvious which script was the live one. The version lives inside
the file and in git history; the filename stays put so that "run Unfold_UV.ms"
is true forever and the update procedure below never changes.

Current contents: Unfold UV V5.9.3 integrated with native AutoSeam V4.0.4.13.
Updated 30 Dec 2026: faster Auto Seam (only edges near a seam are searched, and
Create reuses the Analyse result), new tool names, name-only tooltips. The
export now accepts gaps in Unwrap vertex numbers, as left by a chamfer. To time the original full search, type
`UnfoldUV_SlowSeamSearch = true` in the Listener.

Create Auto Seam adds newly picked edges to the existing seams. After Preview or
a custom Create every seam is selected, so Ctrl+click adds and Alt+click
removes. Analyse followed by Create starts again and replaces all seams.

V5.9 adds two buttons. **Auto UV** plans the seams, unfolds, gives every piece
the same density and packs, on all selected objects. An object without an Unwrap
gets a planar "Auto UV Base" map and an Unwrap UVW; old cut UVs are replaced only
after a question. Several objects share one density and get a report. **Check**
finds and selects flipped, overlapping, stretched (over 2x) and tiny (under 4
pixels) UVs. Settings are kept in `UnfoldUV.ini` in the Max plugcfg folder.

## Install

Copy into the same folder, and only that folder:

    Unfold_UV.ms
    *.png                      (the icons - they must sit beside the .ms)
    RotateUV_AutoSeam.exe      (from the Windows CI artifact)

Any of these works as that folder:

    <the folder you keep the .ms in>
    %LOCALAPPDATA%\Autodesk\3dsMax\<ver>\ENU\scripts\UnfoldUV\
    <3ds Max install>\scripts\UnfoldUV\

The script looks for the EXE next to itself first, then in the two UnfoldUV
folders above. Icons resolve the same way. Delete old copies of the EXE from
anywhere on that search path - an older worker found first is silent and looks
exactly like a seam-quality regression.

Then: Scripting > Run Script > Unfold_UV.ms.

## Two icons are missing from this folder

`RotateUV_AlignBounds.png` and `RotateUV_AlignBounds_Mask.png` are referenced by
the four Align buttons but were not in any package supplied so far. They are
almost certainly already sitting in your working UnfoldUV scripts folder from
an earlier install. Copy them in here and commit them, and this folder is
complete.

Nothing breaks without them: every icon load is guarded with `doesFileExist`,
so the Align buttons simply render without pictures. That is also why their
absence went unnoticed - it is invisible until someone rebuilds from a clean
clone and wonders where the icons went.

## Updating the script

The .ms is shipped verbatim, byte for byte as produced. Nothing in this repo
patches or rewrites it, so a new revision is a straight replacement:

1. Drop the new file in as `Unfold_UV.ms`, keeping the name.
2. Check that no icon reference has appeared that this folder lacks:

       grep -ohE '[A-Za-z0-9_]+\.png' Unfold_UV.ms | sort -u

   Every name it prints must exist here. A new button usually arrives with a
   new icon, and a missing icon is silent.
3. Commit the .ms and any new .png together, in one commit.

There is no step for the EXE. The script passes no command-line flags and
asserts no worker version, so it runs whatever `RotateUV_AutoSeam.exe` it
finds. Worker and script are versioned independently and on purpose.

## Protocol between the script and the worker

The worker writes a seam file the script reads back:

    RUVSEAM 1
    COMPONENTS <n>
    FAILED_COMPONENTS <n>
    UNMATCHED_TRIANGLES <n>
    POLICY <name>
    SEAMS <n>
    SEAM <vertexA> <vertexB>      (repeated)
    END

The script checks the `RUVSEAM` header, reads `COMPONENTS`,
`FAILED_COMPONENTS`, `UNMATCHED_TRIANGLES` and every `SEAM` pair, and ignores
any key it does not recognise. So a worker may add keys without breaking an
older script. Removing or renaming one of the four it reads would break it.

Seam pairs are GEOMETRY vertex indices, in the same numbering as
`snapshotAsMesh`, not UV indices.

Seams may dead-end in the middle of a surface. The curvature and bag relief
passes both cut slits that open a region without separating it, so an unclosed
seam path is normal and correct, not a sign of a broken seam set.

## What else is in this folder

| File | What it is |
|---|---|
| `Install_UnfoldUV.ms` | the installer. Run this once; it places everything and registers the toolbar button |
| `UnfoldUV.mcr` | the toolbar macro. It calls the global `RotateUV_Open`, so do not rename that function |
| `*.png` | the icons. They must stay beside the .ms; the script searches its own folder and the two UnfoldUV folders, never a subfolder |
| `UnfoldUV_Distortion.ms` | standalone UV distortion report, colours and worst-face selection. Independent of the tool; load it alongside when you want numbers |

Three superseded scripts were removed in V4.0.4.2:
`Unfold_UV_Consolidated_SINGLE_TEST.ms`, `Unfold_UV_V401_Native_Polygons_TEST.ms`
and `Rotate_UV_PRO_NATIVE_UNFOLD_V2.ms` with its `.mcr`. `Unfold_UV.ms` is a
strict superset of the first of those - 130 functions against 122, none
dropped, same 3 rollouts and 34 buttons - and it replaces a linear scan with a
sorted binary search, which on a 4,437-face asset is about 27k pair
comparisons instead of 9.0M. Git history still has all of them.

If `Rotate_UV_PRO_NATIVE_UNFOLD_V2.mcr` is still installed in your 3ds Max user
macros folder, delete it there too. It is no longer in this repository, but a
copy already installed keeps registering a second Unfold UV button that looks
for a script name that no longer exists. The installer warns when it finds one.

Older release notes in the repository root describe the state of the project at
earlier versions and name files that have since been removed. That is what they
are for; they are history, not instructions.

## Before you commit a script change

    python -I tools/msqa.py optional_maxscripts/Unfold_UV.ms

CI runs the same command on all four MaxScript files and fails on a hard error.
It exists because nothing else in this repository ever looks inside a .ms: CI
cannot run 3ds Max, so without it a stray bracket ships and Max reports the
fault where the file runs out rather than where the bracket opened. On a
230,000-character script those are thousands of lines apart.

Only errors fail the build. The style findings - api-in-loop, silent-catch,
linear-search - are long-standing and informational, so a clean run still
prints a summary with large counts.

It checks balance with awareness of strings and comments, so a paren inside a
quoted string or a comment is not miscounted. It will not catch a logic error
or a misspelled property name; it catches the class of mistake that stops a
script evaluating at all.
