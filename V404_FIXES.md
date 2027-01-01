# V4.0.4 - the two outstanding defects

The rounded-box seam layout is untouched: 33 of the 35 corpus meshes produce
byte-identical results to V4.0.3.

    src/autoseam_worker.cpp              new relieveClosedBags() pass
    tests/fixtures.py                    chamfer_box() was not a closed mesh
    tests/quality_gate.py                per-mesh min_charts guard
    tests/quality_baseline.json          three entries re-recorded
    tests/worker_version.py        NEW   single source of truth for the version
    tests/run_regression.py              stale chamfer_box/sphere expectations
    tests/test_surface_recognition.py    stale CHAMFERED_BOX expectation
    tests/test_v40_windows_smoke.py      stale chamfer_box seam count
    tests/test_consolidated_symmetry.py  version read from source
    tests/test_stage3_seams.py           version read from source
    .github/workflows/build-windows.yml  version bump, stages V404_FIXES.md
    .gitignore                     NEW   restored; V4.0 had dropped it

----------------------------------------------------------------------

## Issue 1 - prim_chamfer_box: a broken test fixture, not an engine defect

`chamfer_box()` in `tests/fixtures.py` built 6 face quads and 12 edge strips.
Its own comment promised "8 corner tris" as well, and they were never written.
The fixture was therefore an open mesh:

    before:  verts=24 faces=36 edges=66 boundary=24 chi=-6   OPEN, 8 holes
    after:   verts=24 faces=44 edges=66 boundary=0  chi=2    closed solid

Two defects, both now fixed:

1. The eight corner triangles were missing.
2. The twelve edge strips were wound inward while the six face quads faced
   outward - 48 edges with inconsistent orientation. The corner holes had been
   masking this, because a hole is a cheaper explanation than a fold.

The repaired mesh is exactly the convex hull of its own 24 vertices: 44 faces
and volume 922.8160 computed both from the mesh and from the hull, all 24
vertices on the hull, all 44 faces outward.

The engine had been right to decline it. Given a real chamfer box it recognises
it immediately, as a rounded box with one fillet segment:

                    seams  charts  non-disk  stretch  folds  overlaps
    before (open)     7      1         0      1.0000    0      173
    after  (closed)  20      6         0      1.2916    0        0

20 seams is `8N + 12` at N=1, matching the fillet sweep exactly, and 6 charts
matches every other rounded box. The 173 overlaps were a fixture artifact
throughout.

`tests/quality_gate.py` gains a per-mesh `min_charts` guard so this cannot
regress silently: the `primitive` family has no chart floor, so a recognition
fallback here would otherwise only show up indirectly.

----------------------------------------------------------------------

## Issue 2 - asset_production: a real engine defect, now mostly fixed

The 144 boundary edges on the production asset are NOT the cause. Measured by
hop distance from the mesh's own boundary:

  - chart 43: 0 of 416 triangles touch a boundary; nearest is 17 hops away;
    the four folded triangles are 23-24 hops away
  - charts 15 and 1 sit on components that have no boundary at all

### What chart 43 actually was

A bag with a small mouth. `relieveInteriorCurvature()` could not see it: that
pass needs one vertex with angle defect >= 0.30 rad, and chart 43's worst was
0.170, spread thinly over about 51 vertices.

Total curvature is not the criterion either, and a threshold on it would have
made things worse. Across all 225 disk charts in the corpus, the two carrying
the MOST interior curvature both flatten cleanly:

    prim_sphere   chart 0   |K| = 1.884 x 2pi   0 folds   0 overlaps
    asset         chart 3   |K| = 1.928 x 2pi   0 folds   0 overlaps
    asset         chart 43  |K| = 1.390 x 2pi   4 folds  56 overlaps

Curvature above 2pi is not a defect. What separates them is shape - the
isoperimetric ratio `L^2 / A` of the region:

    chart 43                1.02     <- lowest of all 225, by 3x
    asset chart 3           3.16
    prim_sphere chart 0     3.18
    flat disk               12.57 (4pi)

The threshold is 2.0, roughly a factor of two of headroom on both sides, so it
is not fitted to a single measurement. The slit runs from the deepest interior
vertex - the bottom of the bag - out to the mouth, which is what opens it.
Every safety check from the curvature pass is kept: the region must stay one
region and must stay a disk, or the slit is rejected.

### Result

                     seams  charts  stretch   folds  overlaps
    V4.0.3             592    45     13.286     4      115
    V4.0.4             615    45      3.815     0       59

All four foldovers are gone, 56 of the 115 overlaps are gone, and max stretch
drops 71%.

### What changed elsewhere

Exactly one other mesh: `prim_sphere`, 12 -> 24 seams, stretch 6.415 -> 2.246,
still one chart, still zero overlaps. A sphere cut by a single meridian is a bag
by the same measure, so this is the same fix doing the same thing - the asset's
own 960-face sphere component takes the identical path and also improves.

The trade-off, stated plainly: the sphere's second cut is a branch off the
first meridian rather than a second clean meridian, so the seam layout is less
symmetric than before while the distortion is much lower. `--no-bag-relief`
restores V4.0.3 seam planning exactly, on the sphere and the asset both, if the
symmetry matters more than the distortion for your work.

The pass never fires on any rounded box, posed box, perturbed box or the
chamfer box - verified across the whole corpus.

----------------------------------------------------------------------

## What is still open: 59 overlaps on two charts

Both are faceted shells unrolled as a single flat net that folds back over
itself in the plane:

    chart 15   50 tris    6 distinct face planes    53 overlaps
    chart 1   180 tris   20 distinct face planes     6 overlaps

Both have zero interior curvature, zero foldovers, and chart 15 flattens at
stretch exactly 1.0000. The parameterisation is perfect; the net simply
overlaps itself globally.

`L^2 / A` does not catch these. Two asset charts at 650 - far more ribbon-like
than chart 15 at 143 - are completely clean. There is no cheap shape criterion
here, and inventing a threshold would cut charts that are already fine.

Detecting this honestly requires laying the net out in 2D and testing it for
self-intersection, which means a parameteriser inside the seam planner. That is
a feature, not a tweak, and it is deliberately not attempted here.

`--strict` still fails on these 59 overlaps. They are carried in the baseline as
a known defect, not waived.

----------------------------------------------------------------------

## Verification

  - 33 of 35 meshes byte-identical to V4.0.3
  - fillet sweep N = 1,2,3,4,5,6,8,10,16,32 unchanged: seams = 8N + 12,
    6 charts, 0 non-disk, 0 folds, 0 overlaps at every resolution
  - mirror symmetry 0.0000 and intrinsic X/Y/Z reflection drift 0.0000 on all
    ten rounded boxes; seam-path drift unchanged
  - all 15 detector self-tests pass
  - results bit-identical under GCC and clang, and across repeated runs
  - `--no-bag-relief` reproduces V4.0.3 output exactly
  - sources are ASCII-only, no tabs, no trailing whitespace
  - `dist/` holds a Linux build for local checking only; CI builds the EXE

----------------------------------------------------------------------

## Version drift - the CI failure this release caused, and the root cause

Bumping 4.0.3 -> 4.0.4 broke CI, in `tests/run_regression.py`:

    AssertionError: Bad worker version: 'RotateUV_AutoSeam 4.0.4-optionA-rc1'

Five separate files hardcoded the expected version string, and one of them
held it as a regex with escaped dots:

    re.fullmatch(r"RotateUV_AutoSeam 4\.0\.3-optionA-rc1\s*", ...)

An audit that greps for the plain `4.0.3` does not see `4\.0\.3`. That is why
the bump looked complete and was not, and why the failure only appeared after
the push rather than before it.

Fixed at the root rather than by patching the fifth copy. `tests/worker_version.py`
reads `RUV_AUTOSEAM_VERSION` straight out of `src/autoseam_worker.cpp`, and all
five call sites now use it. Nothing hardcodes the version any more, so the next
release is a one-line edit in the .cpp and cannot drift. The helper resolves
`../src/` relative to itself, which holds both in the repository and in the CI
staging tree, since both put `src/` and `tests/` side by side.

Two more stale expectations in `run_regression.py` would have failed the same
step straight afterwards, both consequences of the real fixes above:

    chamfer_box   7 seams, 1 chart   ->  20 seams, 6 charts   (fixture repaired)
    sphere       12 seams            ->  24 seams             (bag relief)

## The whole workflow is now replayed locally before shipping

Both jobs, every step, in the order the YAML runs them: Linux compile, version
assertion, `fixtures.py`, all nine test scripts, `quality_gate.py`, the staging
step, the rebuild from staged sources, and the Windows smoke test against that
rebuild. All pass. The previous package was checked with the quality gate and
the staging step only, which is exactly why `run_regression.py` slipped through.

----------------------------------------------------------------------

## V4.0.4.3 - OilTank: curved caps took the wrong planner

Reported from 3ds Max: a standard OilTank seamed badly, and the SAME tank with
its top and bottom flattened by hand seamed well. Same 98 vertices, same 108
faces, same 204 edges, same loops - only the positions differ.

    1.obj  domed caps   path = hard-surface-net   100 seams   4 charts
    2.obj  flat caps    path = axial               25 seams   3 charts

`tryAxialStandardAssist` finds its stations through
`collectPlanarLoopCandidates`, which sees a ring only where it bounds a large
PLANAR patch. A flat cap is such a patch; a dome is not. So every 3ds Max
primitive with bulging caps - OilTank, Capsule, Spindle - fell through to the
generic net planner.

The rim is not invisible, only unbounded by any plane. Measured on the reported
mesh, dihedral angle by ring:

    dome's own rings       1.9 to 12.7 degrees
    cylinder wall facets   30.0          (360/N at N=12)
    dome/wall rim          64.7          <- the station

A crease test alone is not enough: the wall's vertical facet edges are creased
too, and they bridge the two rims into a single 36-edge graph that is not a
loop at all. So `collectCreasedRingCandidates` establishes the axis of
revolution first, by the same covariance test the rotational path already uses,
and keeps only creased edges running around that axis. What survives must still
be closed, round and planar.

Two gates keep it off everything else:

- Genus 1 is skipped. A torus has creased station rings too, and letting it
  through cut 300 seams across 12 charts where its own two-fundamental-cycle
  planner gives 36 and 1.
- Exactly two stations, which is what "one body between two caps" means. More
  than two is a stepped or detailed lathe, already handled; two components of
  the production asset report five stations each, and admitting them cut 997
  seams across 57 charts instead of 615 across 45, to move max stretch only
  from 3.82 to 3.53.

Result on the reported mesh, matching the flattened control exactly:

                      seams  charts  non-disk  stretch  folds  overlaps
    1.obj before       100     4        0      1.0000     0       0
    1.obj after         25     3        0      1.0380     0       0
    2.obj (unchanged)   25     3        0      1.0000     0       0

The 3.8% stretch is the real cost of not cutting a dome into bands, and it was
confirmed independently before the fix was written: because both meshes share a
topology, 2.obj's seam set was applied verbatim to 1.obj and measured 1.0380.
That number is what a correct planner must reach, not an artefact of it.

### Verification

  - 35 of 35 previously existing corpus meshes byte-identical
  - both reported meshes committed as `tests/primitives/*.obj` and added to the
    corpus as `ref_oiltank_domed` / `ref_oiltank_flat`, with min_charts 3
  - corpus is now 37 meshes
  - results bit-identical under GCC and clang, and across repeated runs

A procedural OilTank was written first and thrown away: a hand-built dome
tangent to the wall has no rim crease at all, took a different planner path and
would have passed while testing nothing. The committed exports are Autodesk's
actual profile, which is the thing that has to keep working.

### Also fixed: fixtures.py left stale meshes behind

It wrote `tests/fx/` without clearing it, and `build_corpus` scans that whole
directory. A renamed or deleted fixture therefore kept being tested from a
stale file indefinitely, with a baseline entry protecting it. Found while
removing the discarded procedural tank, which stayed in the corpus after its
generator was gone. The generator now deletes meshes it no longer produces.

----------------------------------------------------------------------

## V4.0.4.4 - splines: exit 9, and the planner that was missing

Reported from 3ds Max: a spline converted to editable poly, Unwrap applied,
Auto Seam pressed, and the worker refused with exit code 9:

    Native polygon topology conflict: 1 seam edges lie on internal
    triangulation diagonals. No seam file was produced.

Reproduced exactly on the reported mesh. Two separate faults, one hiding the
other.

### Fault 1 - the planner routed a seam through a quad

The offending edge was 7-29, and it is the DIAGONAL of quad (7, 28, 29, 9). The
worker triangulates native polygons on the way in, and every path search then
treated those diagonals as ordinary edges. Unwrap UVW has no such edge, so the
seam could never be selected, and the guard correctly refused rather than emit a
seam network the caller cannot apply.

Fixed where the edges are built, not where they are used: `buildTopo` now leaves
triangulation diagonals out of `vertexEdges`. All nine path searches in this file
walk that list, so one change covers every one of them and any pass added later
inherits the rule automatically. `t.edges` still holds every edge, because face
adjacency, dihedral angles and region boundaries are computed from the
triangulation and must stay complete.

A triangle-only OBJ sets `hasNgons=false` and is untouched: 35 of 35 existing
corpus meshes byte-identical.

### Fault 2 - a bent spline had no planner at all

With the crash fixed, the straight spline came out right by luck: it has an axis,
so `tryAxialStandardAssist` claimed it and gave 3 charts with both caps cut. The
bent one has no axis, fell through to the sphere planner, and was far worse than
the error:

                  charts  stretch   overlaps
    before            2   1131.85        195
    after             6      8.32          0

So `trySweptTubeCaps` was added. It keys on topology, not geometry, which is what
makes it hold for any profile, any amount of bend and any segment count: in the
SOURCE polygon graph a swept tube is a quad grid closed by one cap at each end,
so every cap-rim vertex has valence 3 - two ring edges and one longitudinal - and
every other vertex has valence 4. The valence-3 vertices form exactly two closed
loops. Those loops are the seams, plus one longitudinal run between them, which
opens the wall into a rectangle and leaves each cap a disk.

That is exactly what was asked for: one loop seam, both end caps cut. Verified on
the reported meshes - all 48 cap-rim edges seamed, one longitudinal run per
object, and every seam a real source edge.

It is tried after the existing recognisers, so nothing that already matched can
reach it. 35 of 35 corpus meshes byte-identical.

### Reference meshes are no longer triangulated

`build_corpus` was triangulating everything in `tests/primitives/`, which erased
the n-gon caps and cleared `hasNgons` - so the corpus entry for a reported mesh
tested something other than the mesh that was reported. They are now copied
verbatim. The evaluator reads polygons directly.

### Known defect: ref_spline_bend, 9 UV overlaps

Recorded, not waived. The wall of a sharply bent tube, opened by a single
longitudinal seam, is one long strip that curls in the plane and crosses itself.
Zero foldovers, zero non-disk charts, stretch 2.53 - the parameterisation is
sound, the outline laps itself. It is the same class as the two asset charts
already carried, and it is inherent to cutting one longitudinal seam rather than
several, which is what was asked for. `ref_spline_curvy`, far longer and far more
curved, has none.

### Verification

  - 35 of 35 previously existing corpus meshes byte-identical
  - all three reported meshes committed to `tests/primitives/`; corpus is now 40
  - every repo test passes, including both native-polygon contract tests
  - results bit-identical under GCC and clang, and across repeated runs

----------------------------------------------------------------------

## V4.0.4.5 - splines: one straight seam line (corrects V4.0.4.4)

V4.0.4.4 removed the exit 9 error but its spline seams were wrong, and the
notes above that call them correct are wrong too. The run between the caps was
a shortest path, which cuts round the tube at every bend, and the curvature
relief pass then added side branches. One-corner splines never reached the
spline planner: the axial planner took them first.

Now the seam follows one edge line of the sweep, ring to ring, starting at the
profile's first vertex. No relief slits are added. Bent tubes are recognised
before the axial planner; straight cylinders and boxes keep their old planners.
Splines without caps are supported.

The result equals, edge for edge, the seams stored in the UVs of the artist's
reference file. The 9 overlaps recorded for ref_spline_bend were caused by the
zigzag seam, not inherent, and are gone. ref_spline_curvy max stretch is 2.50
rather than 1.80, because the lower figure was bought with side cuts.

tests/test_spline_tubes.py checks exact seam edges, not chart counts.
Triangulated spline exports are not recognised; the tool exports polygons.

----------------------------------------------------------------------

## V4.0.4.6 - boxes with extruded blocks, pockets and holes

A box with five extruded blocks came out as 23 slivers, or as exit code 9. The
new planner cuts round the foot of each block and the rim of each pocket or
hole, opens each one separately, and leaves the body in one piece with holes.
On the artist's reference it gives the same 47 seams and 6 pieces.

A piece may have holes only if it unfolds flat with no stretch. Curved shapes
keep the one-boundary rule. Seams never cross a flat face, and a face that would
overlap in the layout starts a new piece.

Exit code 9: the last-resort net could cut a triangulation diagonal. It now
keeps each source polygon whole. 44 of 300 random models failed before, 0 now.

The production asset improves from 59 to 6 overlaps (615 to 672 seams, still 45
pieces). All other corpus meshes are unchanged.

Not covered: a block flush with the edge of the face it sits on has no closed
foot loop and uses the old planners. (Bevelled corners: see V4.0.4.7.)

----------------------------------------------------------------------

## V4.0.4.7 - chamfered and rounded blocks

Blocks and pockets with one, some or all edges chamfered or rounded now open as
one piece each, with the foot loop cut. The same holds when the main box is
rounded. On the artist's chamfered model: 95 seams, 8 flat pieces.

- A notched polygon was split as a fan, which gave back-facing triangles and
  hid the block shape. Such polygons are now clipped ear by ear. Faces with an
  extra point along a straight edge are accepted; they were rejected before.
- Where three rounded edges meet, the ball corner stays whole and hangs from one
  fillet. It cannot lie flat; worst stretch in the tests is 1.23.
- Exit code 9: no planner can hand on a cut across the inside of a polygon any
  more. 126 of 196 slightly warped models failed before, 0 now.
- Unfold_UV.ms: the export accepted only gap-free Unwrap vertex numbers. It now
  lines up numbers with gaps and still checks every polygon edge. A mesh that
  really changed under Unwrap is refused, with the reason and what to do.

quality_gate.py accepts a chart with holes on a second proof as well: unwrapped,
every edge keeps its length to 0.2 percent. Hinging alone rejected a long thin
chart whose real stretch is 1.00006. Bands round a cylinder or cone still fail.
Production asset: 45 to 34 pieces, still 6 overlaps.

Known limits:
- All edges rounded with 6 or more segments: an LSCM unwrap can leave a sliver
  of overlap at the ball corners. A stretch-minimising relax clears it. The test
  covers up to 5 segments.
- Radius above about a third of the block's smallest side is close to a ball and
  still goes to the old planners, with poor results.
- A plain rounded box with no blocks is unchanged.

----------------------------------------------------------------------

## V4.0.4.8 - pocket with one rounded edge

On a face with a pocket nearly as large as itself, rounding one pocket edge made
the planner take the face's outer outline for the hole, so the front frame came
off as its own piece. The outline is now chosen by enclosed area. The artist's
two test models are in tests/primitives: 63 seams and 7 pieces, 255 and 8.
No other test model changes. Unfold_UV.ms is the same as in V4.0.4.7.

----------------------------------------------------------------------

## V4.0.4.9 - turned parts: domed bolts, knobs, stepped shafts

A domed bolt was cut by a circle through its smooth dome while its hard rings
were left uncut. New rule for any shape made of rings round one axis: cut every
hard ring (over 50 degrees, or a short chamfer or fillet adding up to that),
then open each section with one straight line. A flat or shallow cap gets no
line; a dome gets one from rim to tip. On the artist's model: the same 75 seams
and 3 pieces. Only the angle of the line round the axis can differ.

Plain cylinders and oil tanks keep the axial planner. Stepped shafts no longer
go to the spline planner, which took them for bent tubes.

Production asset: overlaps 6 to 0, no outstanding defects left; its turned part
is now split at its steps, so 34 to 42 pieces and 661 to 794 seams.

A dome opened by one line always stretches: about 1.8 to 2.6 at the tip.
Unfold_UV.ms is unchanged since V4.0.4.7.

----------------------------------------------------------------------

## V4.0.4.10 - key caps and covers; small ridges stay attached

Lid and wall: a straight or tapered wall with at least two gently bent upright
edges and one or two lids. Each lid is cut round its rim and the wall opens with
one line down its hardest corner. On the artist's key cap this gives the same 19
seams, edge for edge.

A hair-thin groove stays on its lid (up to 8 percent of the lid's width deep),
but only on a compact lid. On a long narrow one the unwrap folds over, so there
the groove is still cut. The key cap's groove costs local stretch (4.6 at its
thin walls); that is the artist's choice.

Turned parts: V4.0.4.9 cut every ring of every tiny ridge - 567 seams on the
artist's ridged post. Surfaces shorter than 8 percent of the largest radius now
stay with their neighbour, and a seam is made only where the outline changes
direction between two proper surfaces: 105 seams and 5 pieces, the same rings as
the artist's. Do not use V4.0.4.9.

Unfold_UV.ms is unchanged since V4.0.4.7.

----------------------------------------------------------------------

## V4.0.4.11 - boxes as one net, thin plates as a butterfly

A plain box came out as four pieces with 10 seams. It now opens as one connected
net with 7, as in the artist's reference (which long side carries the lid may be
the mirror image). Chamfered and gently tapered boxes follow the same rule. This
also corrects V4.0.4.10, which cut boxes with all edges chamfered badly.

A thin plate (thickness up to 0.3 of the square root of its face area) keeps its
two faces joined through the longest edge wall; the other edge walls unroll as
one strip, or stay attached when they are very short. On the artist's two tapered
plates: the same 10 seams, edge for edge. Plates with holes are not covered.

Other flat-sided bodies use the same net layout when it gives at most 4 pieces.
Of 300 random extruded models, those with a fault fall from 62 to 10 and seams
across flat faces from 54 to 0. Production asset: 42 to 43 pieces, 794 to 867
seams, still no defects. Unfold_UV.ms is unchanged since V4.0.4.7.

----------------------------------------------------------------------

## V4.0.4.12 - covers and boxes with thin ribs or grooves

A box with thin raised ribs running over its corners was cut along the ribs.
Each side is now one piece that keeps its part of the ribs, and seams follow the
corners. On the artist's ribbed cover: the same 40 seams, edge for edge. That
includes the tiny end faces of the ribs, which stay separate as in the
reference.

The rule applies when a rib crosses a side and at least half of the sides carry
one. A rib is a strip under about 1.5 percent of the part's size wide, with a
hard edge along it. Such a body opens as separate sides, not as one net, because
ribs crossing a corner cannot fold flat with it. No other test model changes.
Unfold_UV.ms is unchanged since V4.0.4.7.

## V4.0.4.13 - ChamferBox: clean loops for every segment count

A ChamferBox with length, width or height segments lost its clean loops at 3, 5,
7, 8, 9 and 10 fillet segments. The clean-loop solver looked for one uncut edge
along the body; side segments split that edge, so the older path finder took over
and stepped sideways (odd counts) or round the corner (8 and above). Large fillets
had the same effect, because their flat faces were too small to be recognised.

- `ruvExactRoundedBoxAxes`: recognises the shape itself - every point one fillet
  radius from the same inner box - for any fillet size, any segments, any rotation
  and after uneven scaling. Only such a box takes this route.
- The body is read from the outline, not from one long edge.
- Changed on purpose: fillets over about 25% of the box, and long boxes at 2
  segments, now give the same six panels as the other sizes.
- `tests/test_chamferbox_segments.py`: 1344 boxes, 1 to 12 fillet segments
  (V4.0.4.12 passes 299 of them). 99 of 100 other models are unchanged; the last
  one has an equal, mirrored network.

Not covered: very small boxes (under about 1 unit) exported with rounded
coordinates can still fall back to the older path (5 of 600 random boxes).

## V4.0.4.14 - OilTank: the cap height no longer changes the seams

Above about half the radius the dome's own rings passed the 20 degree crease
limit, so the tank was cut at 4 to 8 rings; near a half ball it fell through to
the sphere planner. Blended and rotated tanks were unstable at any cap height.

`tryCappedTank` reads the shape ring by ring from pole to pole: a straight round
wall with a bulging cap at each end gets its two rims and one straight line.
The line follows the tank's first column. Before, it was picked among equal
columns by rounding noise, so it moved (41-53 domed, 44-56 flat on the reference).

- OilTank, Capsule and Spindle share the shape, so Capsule now has this layout too.
- `tests/test_capped_tank.py`: 1530 tanks; the cut edges must be identical at every
  cap height, in any pose, and from triangles.
- 97 of 100 other models unchanged; the other three are domed OilTanks whose line
  moved to the first column.

A cap close to a half ball is still one piece, so it stretches towards its rim.

### Also in V4.0.4.14 - a model is never refused

- Repeated points, self-touching polygons, polygons without area, unreadable points
  and bad indices no longer stop the worker (exit 4). Before, 55% of 1500 damaged
  test models were refused.
- A part no planner can handle falls back to a plain plan (`FAILED_COMPONENTS`
  counts them). `--safe` uses only that plan. Exit 9 is gone: an edge that is not
  on a polygon is left out of the result.
- `openRegionShortest` replaces the last-resort net, which shredded rough models
  (1939 cuts on an 1800-polygon rock, now 42) and took minutes on large ones.
- `tests/test_broken_models.py`: 1500 damaged models and 24 rough ones.

Unfold UV 5.9.5: Esc stops Auto UV, Check, Analyse, Preview, Create, Unfold, Relax
and Straighten, and ends the worker if it is running. Auto Seam problems are shown
in the prompt line and the Listener, not in a window.

Not covered: a block with hundreds of tunnels can still take about half a minute.
