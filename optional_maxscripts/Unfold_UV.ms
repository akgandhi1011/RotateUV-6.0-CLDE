/*
    Unfold UV V5.9.5 + Native AutoSeam V4.0.4 (integrated editable source)
    V5.9 adds Auto UV, UV Check and remembered settings.
    Includes V5.8 projection/selection tools, V5.7 custom rotation,
    V5.6 progressive/multi-stitch and V4.0.4 native polygon seam export.
    Stitch panel compacted with a minimal one-line status.
    Run alongside a compatible RotateUV_AutoSeam.exe (not embedded).
    Category : Unfold UV
    Created by: akg_ai
    Pro rebuild based on UV_RotateTool.ms

    Main changes:
    - Safer local state / no leaked working globals
    - Reliable capture reset in Auto and Manual modes
    - Single undo transaction per command
    - Restores captured UV edge selection after operations
    - Auto-detects an Unwrap UVW modifier on a single selected object
    - Validates captured modifier / object state before use
    - Angle Snap is safely suspended/restored on 3ds Max 2026+
    - No blind Angle Snap toggle on older versions
    - Independent island rotation
    - Automatic rotation centers: island center for Auto, edge center for Manual
    - Single native Professional Minimal-Seam planner; no competing legacy seam engine
    - Apply replaces the Peel/Pelt seam set directly without resetting UVWs
    - Unfold3D uses explicit Peel seams; no seam = no destructive solve
    - Pro quad-grid Straighten UV / Straighten Shell
    - Rotation presets and custom angle
    - Auto compact-fit Horizontal / Vertical orientation using true UV connected components
    - Manual selected-edge Horizontal / Vertical orientation
    - Bottom / Top / Left / Right shell-bound alignment
    - Max-style Arrange Elements UI using native EditUVW icons
    - Horizontal row / Vertical column UV island arrangement
    - Compact Block H with dedicated horizontal-compaction icon plus native 3ds Max Pack Together on the V button
    - One-click Rescale Elements using Unwrap UVW RescaleCluster
    - Exact bounding-box spacing in UV units; preserves scale unless Rescale is enabled
    - Status feedback and compact Help
*/

global UnfoldUV_SlowSeamSearch = false
global RotateUV_Open
global RotateUV_SourceDir
global RotateUV_MakeTopMost
global rol_UnfoldUV_Stitch
global UnfoldUV_V51_NativeStitch
global UnfoldUV_V51_StitchDialog
-- V5.6 Stitch additions: these functions do not modify the existing UV algorithms.
global UnfoldUV_V56_Progressive
global UnfoldUV_V56_MultiStitch
global UnfoldUV_V56_Preview

try
(
    local rotateUVSourceFile = getSourceFileName()
    RotateUV_SourceDir = if rotateUVSourceFile != undefined and rotateUVSourceFile != "" then getFilenamePath rotateUVSourceFile else ""
)
catch(RotateUV_SourceDir = "")

-- Apply topmost once on opening, never in a repeating timer.
-- IMPORTANT: Only change a window whose title starts with "Unfold UV".
-- Do not elevate the 3ds Max main window or a CUI docking host.
-- This avoids periodic Z-order changes while dragging geometry or UVs.
fn RotateUV_MakeTopMost ro =
(
    try
    (
        local h = ro.hwnd
        if h != 0 do
        (
            local isFloating = true
            try
            (
                if ro.dialogBar do isFloating = ((cui.getDockState ro) == #cui_floatable)
            )
            catch(isFloating = true)

            if isFloating do
            (
                local py =
                    "import ctypes\n" +
                    "from ctypes import wintypes\n" +
                    "u = ctypes.windll.user32\n" +
                    "u.GetParent.argtypes = [wintypes.HWND]\n" +
                    "u.GetParent.restype = wintypes.HWND\n" +
                    "u.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]\n" +
                    "u.GetWindowTextW.restype = ctypes.c_int\n" +
                    "u.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wintypes.UINT]\n" +
                    "u.SetWindowPos.restype = wintypes.BOOL\n" +
                    "h = " + (h as string) + "\n" +
                    "max_h = " + ((windows.getMAXHWND()) as string) + "\n" +
                    "chosen = 0\n" +
                    "candidate = h\n" +
                    "for _ in range(12):\n" +
                    "    if not candidate or candidate == max_h: break\n" +
                    "    title = ctypes.create_unicode_buffer(256)\n" +
                    "    u.GetWindowTextW(wintypes.HWND(candidate), title, 256)\n" +
                    "    if title.value.strip().startswith('Unfold UV'): chosen = candidate\n" +
                    "    parent = u.GetParent(wintypes.HWND(candidate))\n" +
                    "    if not parent or parent == candidate: break\n" +
                    "    candidate = parent\n" +
                    "if chosen and chosen != max_h:\n" +
                    "    u.SetWindowPos(wintypes.HWND(chosen), wintypes.HWND(-1), 0, 0, 0, 0, 0x0213)\n"
                python.Execute py throwOnError:false clearUndoBuffer:false
            )
        )
    )
    catch()
)


-- V5.1 optional Stitch panel: native Unwrap UVW operations only.
-- Does not alter existing Auto Seam, Rotate, Align, Pack or Unfold code.
fn UnfoldUV_V51_FindAsset assetName =
(
    local found = ""
    local dirs = #()
    if RotateUV_SourceDir != undefined and RotateUV_SourceDir != "" do append dirs RotateUV_SourceDir
    try(append dirs ((getDir #userScripts) + "\\UnfoldUV\\"))catch()
    try(append dirs ((getDir #scripts) + "\\UnfoldUV\\"))catch()
    for dirPath in dirs while found == "" do
    (
        local candidate = dirPath + assetName
        if doesFileExist candidate do found = candidate
    )
    found
)

fn UnfoldUV_V51_Report txt =
(
    try(rol_UnfoldUV_Stitch.lbl_stitchStatus.text = txt)catch()
    try(rol_RotateUV.lbl_status.text = txt)catch()
)

fn UnfoldUV_V51_GetActiveUnwrap =
(
    local found = undefined
    local modObj = undefined
    try(modObj = modPanel.getCurrentObject())catch()
    if modObj != undefined and classOf modObj == Unwrap_UVW then
        found = modObj
    else if selection.count == 1 then
    (
        for m in selection[1].modifiers while found == undefined do
            if classOf m == Unwrap_UVW do found = m
        if found != undefined do
        (
            try(max modify mode)catch()
            try(modPanel.setCurrentObject found)catch()
        )
    )
    found
)

fn UnfoldUV_V51_HasStitchSelection uvMod =
(
    local mode = 0
    local n = 0
    try(mode = uvMod.getTVSubObjectMode())catch(mode = 0)
    case mode of
    (
        1: try(n = (uvMod.getSelectedVertices() as array).count)catch(n = 0)
        2: try(n = (uvMod.getSelectedEdges() as array).count)catch(n = 0)
        default: n = 0
    )
    n > 0
)

fn UnfoldUV_V51_NativeStitch align bias labelText =
(
    local uvMod = UnfoldUV_V51_GetActiveUnwrap()
    if uvMod == undefined then
    (
        UnfoldUV_V51_Report "Select object + Unwrap UVW."
        return false
    )
    if not (UnfoldUV_V51_HasStitchSelection uvMod) then
    (
        UnfoldUV_V51_Report "Select UV border edges/verts."
        return false
    )

    local ok = false
    local clampedBias = bias as float
    if clampedBias < 0.0 do clampedBias = 0.0
    if clampedBias > 1.0 do clampedBias = 1.0
    undo "Unfold UV - Stitch" on
    (
        try
        (
            uvMod.stitchVerts align clampedBias
            ok = true
        )
        catch
        (
            format "Unfold UV Stitch failed: %\n" (getCurrentException())
            ok = false
        )
    )
    if ok then
    (
        try(uvMod.updateMap())catch()
        try(uvMod.invalidateView())catch()
        try(redrawViews())catch()
        UnfoldUV_V51_Report ("Stitched " + labelText + ".")
    )
    else UnfoldUV_V51_Report "Stitch failed (F11)."
    ok
)

fn UnfoldUV_V51_StitchDialog =
(
    local uvMod = UnfoldUV_V51_GetActiveUnwrap()
    if uvMod == undefined then
    (
        UnfoldUV_V51_Report "Select object + Unwrap UVW."
        return false
    )
    if not (UnfoldUV_V51_HasStitchSelection uvMod) then
    (
        UnfoldUV_V51_Report "Select UV border edges/verts."
        return false
    )
    local ok = false
    try
    (
        uvMod.stitchVertsDialog()
        ok = true
    )
    catch
    (
        format "Unfold UV Stitch dialog error: %\n" (getCurrentException())
    )
    if ok then UnfoldUV_V51_Report "Settings opened."
    else UnfoldUV_V51_Report "Settings unavailable (F11)."
    ok
)

-- V5.6: One-boundary-at-a-time progressive stitch and bounded multi-stitch.
-- Built from actual geometry-edge adjacency and UV-edge connected components.
-- Non-manifold geometry edges are skipped. No timer, focus changes, or auto-start.
-- Native stitchVerts performs the actual join; only selected matching boundary
-- UV vertices are exposed to it. Every batch has a strict step limit.
fn UnfoldUV_V56_CompareEdge a b =
(
    if a[1] < b[1] then -1 else
    if a[1] > b[1] then 1 else
    if a[2] < b[2] then -1 else
    if a[2] > b[2] then 1 else 0
)

fn UnfoldUV_V56_ReadTopology uvMod =
(
    local nf = 0
    try(nf = uvMod.numberPolygons())catch(nf = 0)
    if nf < 1 then return undefined

    local geomEdges = #()
    local uvEdges = #()
    local faceAdj = for i = 1 to nf collect #{}
    local faceIds = #()
    faceIds.count = nf

    for f = 1 to nf do
    (
        local nPts = 0
        try(nPts = uvMod.numberPointsInFace f)catch(nPts = 0)
        if nPts > 1 do
        (
            local geoV = #()
            local uvV = #()
            for k = 1 to nPts do
            (
                local g = 0
                local t = 0
                try(g = uvMod.getVertexGeomIndexFromFace f k)catch(g = 0)
                try(t = uvMod.getVertexIndexFromFace f k)catch(t = 0)
                append geoV g
                append uvV t
            )
            for k = 1 to nPts do
            (
                local k2 = if k == nPts then 1 else k + 1
                local a = geoV[k]
                local b = geoV[k2]
                local u = uvV[k]
                local v = uvV[k2]
                if a > 0 and b > 0 and a != b and u > 0 and v > 0 and u != v do
                (
                    append geomEdges #(amin a b, amax a b, f, u, v)
                    append uvEdges #(amin u v, amax u v, f)
                )
            )
        )
    )

    if uvEdges.count < 1 then return undefined
    qsort uvEdges UnfoldUV_V56_CompareEdge
    local i = 1
    while i <= uvEdges.count do
    (
        local j = i + 1
        while j <= uvEdges.count and uvEdges[j][1] == uvEdges[i][1] and uvEdges[j][2] == uvEdges[i][2] do j += 1
        if (j-i) > 1 do
        (
            local firstFace = uvEdges[i][3]
            for k = i+1 to j-1 do
            (
                local otherFace = uvEdges[k][3]
                if otherFace != firstFace do
                (
                    faceAdj[firstFace][otherFace] = true
                    faceAdj[otherFace][firstFace] = true
                )
            )
        )
        i = j
    )

    local components = #()
    for startFace = 1 to nf do
    (
        if faceIds[startFace] == undefined do
        (
            local nextID = components.count + 1
            local faces = #{}
            local queue = #(startFace)
            local q = 1
            faceIds[startFace] = nextID
            while q <= queue.count do
            (
                local f = queue[q]
                q += 1
                faces[f] = true
                for n in faceAdj[f] do
                (
                    if faceIds[n] == undefined do
                    (
                        faceIds[n] = nextID
                        append queue n
                    )
                )
            )
            append components faces
        )
    )
    qsort geomEdges UnfoldUV_V56_CompareEdge
    #(faceIds, components, geomEdges)
)

-- Returns the first safe shared geometry edge connecting a seed UV island to
-- a different UV island. The two geometry faces must be the ONLY edge owners.
fn UnfoldUV_V56_FindNext topo seedFaces allowedFaces =
(
    if topo == undefined then return undefined
    local ids = topo[1]
    local edges = topo[3]
    local seedComponents = #{}
    for f in seedFaces do
    (
        if f >= 1 and f <= ids.count and ids[f] != undefined do
            seedComponents[ids[f]] = true
    )
    if seedComponents.isEmpty then return undefined

    local i = 1
    while i <= edges.count do
    (
        local j = i + 1
        while j <= edges.count and edges[j][1] == edges[i][1] and edges[j][2] == edges[i][2] do j += 1
        if j - i == 2 do
        (
            local a = edges[i]
            local b = edges[i+1]
            local ca = ids[a[3]]
            local cb = ids[b[3]]
            if ca != cb do
            (
                local aSeed = seedComponents[ca]
                local bSeed = seedComponents[cb]
                if aSeed != bSeed do
                (
                    local otherFace = if aSeed then b[3] else a[3]
                    if allowedFaces == undefined or allowedFaces[otherFace] then
                        return #(a, b)
                )
            )
        )
        i = j
    )
    undefined
)

-- Nearby means original shell plus all shells immediately bordering it,
-- before any stitches are performed. Connected means unrestricted growth.
fn UnfoldUV_V56_NearbyAllowed topo seedFaces =
(
    if topo == undefined then return #{}
    local ids = topo[1]
    local comps = topo[2]
    local edges = topo[3]
    local seedIDs = #{}
    for f in seedFaces do
    (
        if f >= 1 and f <= ids.count and ids[f] != undefined do
            seedIDs[ids[f]] = true
    )
    local allowIDs = copy seedIDs
    local i = 1
    while i <= edges.count do
    (
        local j = i+1
        while j <= edges.count and edges[j][1] == edges[i][1] and edges[j][2] == edges[i][2] do j += 1
        if j - i == 2 do
        (
            local aID = ids[edges[i][3]]
            local bID = ids[edges[i+1][3]]
            if aID != bID do
            (
                if seedIDs[aID] do allowIDs[bID] = true
                if seedIDs[bID] do allowIDs[aID] = true
            )
        )
        i = j
    )
    local allowedFaces = #{}
    for id in allowIDs do allowedFaces += comps[id]
    allowedFaces
)

fn UnfoldUV_V56_GetSeed uvMod =
(
    local mode = 0
    try(mode = uvMod.getTVSubObjectMode())catch()
    if mode != 3 then return #{}
    local selected = #{}
    try(selected = copy (uvMod.getSelectedFaces()))catch()
    selected
)

-- One actual native stitch. Returns true only if the UV topology now joins
-- the two candidate faces. The calling function manages Undo + selection.
fn UnfoldUV_V56_JoinPair uvMod pair align bias =
(
    if pair == undefined then return false
    local a = pair[1]
    local b = pair[2]
    local verts = #{}
    for t in #(a[4],a[5],b[4],b[5]) do if t > 0 do verts[t] = true
    if verts.numberSet < 2 then return false

    local ok = false
    try
    (
        uvMod.setTVSubObjectMode 1
        uvMod.selectVertices verts
        uvMod.stitchVerts align bias
        local nowTopo = UnfoldUV_V56_ReadTopology uvMod
        if nowTopo != undefined then
        (
            local ids = nowTopo[1]
            if a[3] <= ids.count and b[3] <= ids.count do
                ok = (ids[a[3]] == ids[b[3]])
        )
    )
    catch(format "Unfold UV V5.6 Stitch: %\n" (getCurrentException()))
    ok
)

fn UnfoldUV_V56_Preview connectedScope =
(
    local uvMod = UnfoldUV_V51_GetActiveUnwrap()
    if uvMod == undefined then
    (
        UnfoldUV_V51_Report "Select object + Unwrap UVW."
        return false
    )
    local seed = UnfoldUV_V56_GetSeed uvMod
    if seed.isEmpty then
    (
        UnfoldUV_V51_Report "Select a UV face."
        return false
    )
    local topo = UnfoldUV_V56_ReadTopology uvMod
    if topo == undefined then return false
    local allowed = if connectedScope then undefined else (UnfoldUV_V56_NearbyAllowed topo seed)
    local nextPair = UnfoldUV_V56_FindNext topo seed allowed
    if nextPair == undefined then
        UnfoldUV_V51_Report "No adjacent shell."
    else
        UnfoldUV_V51_Report ("Next edge: " + (nextPair[1][1] as string) + "-" + (nextPair[1][2] as string) + ".")
    (nextPair != undefined)
)

fn UnfoldUV_V56_Progressive align bias =
(
    local uvMod = UnfoldUV_V51_GetActiveUnwrap()
    if uvMod == undefined then
    (
        UnfoldUV_V51_Report "Select object + Unwrap UVW."
        return false
    )
    local seed = UnfoldUV_V56_GetSeed uvMod
    if seed.isEmpty then
    (
        -- Retain the old native Stitch behaviour for manually selected
        -- border edges or vertices (V5.5 functionality).
        if UnfoldUV_V51_HasStitchSelection uvMod then
            return (UnfoldUV_V51_NativeStitch align bias "manual")
        UnfoldUV_V51_Report "Select UV face or border edges."
        return false
    )
    local topo = UnfoldUV_V56_ReadTopology uvMod
    local pair = UnfoldUV_V56_FindNext topo seed undefined
    if pair == undefined then
    (
        UnfoldUV_V51_Report "No adjacent shell left."
        return false
    )
    local selectionSaved = UnfoldUV_V52_SaveSelection uvMod
    local done = false
    undo "Unfold UV - Progressive Stitch" on
    (
        done = UnfoldUV_V56_JoinPair uvMod pair align bias
        UnfoldUV_V52_RestoreSelection uvMod selectionSaved
    )
    try(uvMod.updateMap())catch()
    try(uvMod.invalidateView())catch()
    try(redrawViews())catch()
    if done then UnfoldUV_V51_Report "One shell stitched."
    else UnfoldUV_V51_Report "Stitch failed (Undo if needed)."
    done
)

fn UnfoldUV_V56_MultiStitch align bias connectedScope maxJoins confirmFirst =
(
    local uvMod = UnfoldUV_V51_GetActiveUnwrap()
    if uvMod == undefined then
    (
        UnfoldUV_V51_Report "Select object + Unwrap UVW."
        return false
    )
    local seed = UnfoldUV_V56_GetSeed uvMod
    if seed.isEmpty then
    (
        UnfoldUV_V51_Report "Select UV faces first."
        return false
    )
    local topo = UnfoldUV_V56_ReadTopology uvMod
    if topo == undefined then return false
    local allowed = if connectedScope then undefined else (UnfoldUV_V56_NearbyAllowed topo seed)
    local candidate = UnfoldUV_V56_FindNext topo seed allowed
    if candidate == undefined then
    (
        UnfoldUV_V51_Report "No adjacent shells."
        return false
    )
    local cap = amax 1 (amin 100 maxJoins)
    if confirmFirst do
    (
        local msg = ("Multi-Stitch will join up to " + (cap as string) + " adjacent shells in ONE Undo step.\n\nScope: " + (if connectedScope then "All Connected" else "Direct Neighbors") + ".\nContinue?")
        if not (queryBox msg title:"Unfold UV - Multi-Stitch") then return false
    )
    local saved = UnfoldUV_V52_SaveSelection uvMod
    local joined = 0
    local failed = false
    undo "Unfold UV - Multi-Stitch" on
    (
        while joined < cap and candidate != undefined and not failed do
        (
            local didJoin = UnfoldUV_V56_JoinPair uvMod candidate align bias
            if didJoin then
            (
                joined += 1
                topo = UnfoldUV_V56_ReadTopology uvMod
                candidate = UnfoldUV_V56_FindNext topo seed allowed
            )
            else failed = true
        )
        UnfoldUV_V52_RestoreSelection uvMod saved
    )
    try(uvMod.updateMap())catch()
    try(uvMod.invalidateView())catch()
    try(redrawViews())catch()
    if joined > 0 then
        UnfoldUV_V51_Report ("Stitched " + (joined as string) + " shell(s).")
    else
        UnfoldUV_V51_Report "No joins (Undo if needed)."
    (joined > 0)
)

-- V5.2 Pixel / Texel Density: isolated native Unwrap UVW functions.
-- Formula: px per physical unit = sqrt(UV area / geometry area) *
-- sqrt(texture width * texture height) * system-units-per-physical-unit.
-- No packing, geometry modification or background callbacks.
global rol_UnfoldUV_Density

fn UnfoldUV_V52_DensityReport messageText =
(
    try(rol_UnfoldUV_Density.lbl_densityStatus.text = messageText)catch()
    try(rol_RotateUV.lbl_status.text = messageText)catch()
)

fn UnfoldUV_V52_SaveSelection uvMod =
(
    local mode = 0
    local verts = #{}
    local edges = #{}
    local faces = #{}
    try(mode = uvMod.getTVSubObjectMode())catch()
    try(verts = copy (uvMod.getSelectedVertices()))catch()
    try(edges = copy (uvMod.getSelectedEdges()))catch()
    try(faces = copy (uvMod.getSelectedFaces()))catch()
    #(mode,verts,edges,faces)
)

fn UnfoldUV_V52_RestoreSelection uvMod saved =
(
    if saved == undefined or saved.count < 4 then return false
    local ok = true
    try
    (
        uvMod.setTVSubObjectMode 1
        uvMod.selectVertices saved[2]
        uvMod.setTVSubObjectMode 2
        uvMod.selectEdges saved[3]
        uvMod.setTVSubObjectMode 3
        uvMod.selectFaces saved[4]
        if saved[1] >= 0 and saved[1] <= 3 do uvMod.setTVSubObjectMode saved[1]
    )
    catch(ok = false)
    ok
)

fn UnfoldUV_V52_ActiveFaceSelection uvMod saved =
(
    local faces = #{}
    case saved[1] of
    (
        1:
        (
            if not saved[2].isEmpty do
            (
                uvMod.setTVSubObjectMode 3
                uvMod.selectFaces #{}
                uvMod.setTVSubObjectMode 1
                uvMod.selectVertices saved[2]
                uvMod.vertToFaceSelect()
                faces = copy (uvMod.getSelectedFaces())
            )
        )
        2:
        (
            if not saved[3].isEmpty do
            (
                uvMod.setTVSubObjectMode 3
                uvMod.selectFaces #{}
                uvMod.setTVSubObjectMode 2
                uvMod.selectEdges saved[3]
                uvMod.edgeToFaceSelect()
                faces = copy (uvMod.getSelectedFaces())
            )
        )
        3: faces = copy saved[4]
    )
    faces
)

-- Returns a record per selected complete UV shell:
-- #(faceBitArray, vertexBitArray, UVarea, geomArea).
-- The original selections/mode are restored before returning.
fn UnfoldUV_V52_CollectShells uvMod =
(
    local saved = UnfoldUV_V52_SaveSelection uvMod
    local shells = #()
    local ok = true
    try
    (
        local seeds = UnfoldUV_V52_ActiveFaceSelection uvMod saved
        if seeds != undefined and not seeds.isEmpty do
        (
            local visited = #{}
            for faceID in seeds do
            (
                if not visited[faceID] do
                (
                    uvMod.setTVSubObjectMode 3
                    uvMod.selectFaces #{faceID}
                    uvMod.selectElement()
                    local faceSet = copy (uvMod.getSelectedFaces())
                    if faceSet.isEmpty do faceSet = #{faceID}
                    visited += faceSet

                    uvMod.setTVSubObjectMode 1
                    uvMod.selectVertices #{}
                    uvMod.setTVSubObjectMode 3
                    uvMod.selectFaces faceSet
                    uvMod.faceToVertSelect()
                    local vertSet = copy (uvMod.getSelectedVertices())

                    local areaU = 0.0
                    local areaG = 0.0
                    local left = 0.0
                    local top = 0.0
                    local wd = 0.0
                    local ht = 0.0
                    uvMod.getArea faceSet &left &top &wd &ht &areaU &areaG
                    if not vertSet.isEmpty and areaU > 0.0000000001 and areaG > 0.0000000001 do
                        append shells #(faceSet, vertSet, areaU, areaG)
                )
            )
        )
    )
    catch
    (
        format "Unfold UV Density selection error: %\n" (getCurrentException())
        ok = false
    )
    UnfoldUV_V52_RestoreSelection uvMod saved
    if ok then shells else undefined
)

fn UnfoldUV_V52_UnitScale unitIndex =
(
    local lengthValue = 0.0
    try(lengthValue = units.decodeValue (if unitIndex == 2 then "1m" else "1cm"))catch(lengthValue = 0.0)
    lengthValue
)

fn UnfoldUV_V52_Measure texWidth texHeight unitIndex =
(
    if selection.count != 1 then
    (
        UnfoldUV_V52_DensityReport "Select one object with Unwrap UVW."
        return undefined
    )
    local uvMod = UnfoldUV_V51_GetActiveUnwrap()
    if uvMod == undefined then
    (
        UnfoldUV_V52_DensityReport "Select one object with Unwrap UVW."
        return undefined
    )
    local shells = UnfoldUV_V52_CollectShells uvMod
    if shells == undefined then
    (
        UnfoldUV_V52_DensityReport "Cannot read UV shell areas; see Listener."
        return undefined
    )
    if shells.count < 1 then
    (
        UnfoldUV_V52_DensityReport "Select UV shell faces, edges or vertices."
        return undefined
    )
    local scaleForUnit = UnfoldUV_V52_UnitScale unitIndex
    if scaleForUnit <= 0.0 then
    (
        UnfoldUV_V52_DensityReport "Scene system-unit conversion failed."
        return undefined
    )
    local totalUV = 0.0
    local totalGeom = 0.0
    for item in shells do
    (
        totalUV += item[3]
        totalGeom += item[4]
    )
    if totalGeom <= 0.0 then return undefined
    local resultDensity = (sqrt (totalUV / totalGeom)) * (sqrt ((texWidth as float) * (texHeight as float))) * scaleForUnit
    #(resultDensity, shells.count, shells, uvMod, scaleForUnit)
)

fn UnfoldUV_V52_Apply targetDensity texWidth texHeight unitIndex =
(
    if targetDensity <= 0.0 then
    (
        UnfoldUV_V52_DensityReport "Target density must be greater than zero."
        return false
    )
    local info = UnfoldUV_V52_Measure texWidth texHeight unitIndex
    if info == undefined then return false
    local uvMod = info[4]
    local pixelFactor = (sqrt ((texWidth as float) * (texHeight as float))) * info[5]
    local allUsed = #{}
    local plans = #()
    -- Pre-validate before editing any UVs.
    for item in info[3] do
    (
        if not (allUsed * item[2]).isEmpty then
        (
            UnfoldUV_V52_DensityReport "UV shells share vertices; cannot scale safely."
            return false
        )
        allUsed += item[2]
        local currentDensity = (sqrt (item[3] / item[4])) * pixelFactor
        if currentDensity <= 0.00000001 then return false
        local factor = (targetDensity as float) / currentDensity
        if factor < 0.001 or factor > 1000.0 then
        (
            UnfoldUV_V52_DensityReport "Scale factor out of safe range."
            return false
        )
        append plans #(item[2], factor)
    )

    local applied = true
    undo "Unfold UV - Pixel Density" on
    (
        try
        (
            for plan in plans do
            (
                local verts = plan[1]
                local factor = plan[2]
                local pts = #()
                local low = [1e20,1e20,0]
                local high = [-1e20,-1e20,0]
                for vertID in verts do
                (
                    local position = uvMod.getVertexPosition 0 vertID
                    append pts #(vertID, position)
                    low.x = amin low.x position.x
                    low.y = amin low.y position.y
                    high.x = amax high.x position.x
                    high.y = amax high.y position.y
                )
                local centerUV = (low + high) / 2.0
                for entry in pts do
                (
                    local oldP = entry[2]
                    local newP = [centerUV.x + (oldP.x-centerUV.x)*factor, centerUV.y + (oldP.y-centerUV.y)*factor, oldP.z]
                    uvMod.setVertexPosition 0 entry[1] newP
                )
            )
        )
        catch
        (
            format "Unfold UV Pixel Density Apply failed: %\n" (getCurrentException())
            applied = false
        )
    )
    if applied then
    (
        try(uvMod.updateMap())catch()
        try(uvMod.invalidateView())catch()
        try(redrawViews())catch()
        UnfoldUV_V52_DensityReport ((plans.count as string) + " shells set to " + (formattedPrint targetDensity format:".3f") + (if unitIndex == 2 then " px/m" else " px/cm") + ".")
    )
    else UnfoldUV_V52_DensityReport "Density apply failed; use Undo if needed."
    applied
)

-- V5.9 UV Check: reads the map and measures it. Nothing here changes a UV.
global rol_UnfoldUV_Check
global rol_UnfoldUV_Report
global UnfoldUV_V59_Last = undefined
global UnfoldUV_V59_Rows = #()

-- One record per polygon: #(geometry vertices, texture vertices).
-- Esc stops the running command. Long loops ask now and then; the answer stays
-- "yes" until the next command starts.
global UnfoldUV_StopAsked = false
fn UnfoldUV_StopPressed =
(
    if not UnfoldUV_StopAsked do try(if keyboard.escPressed do UnfoldUV_StopAsked = true)catch()
    UnfoldUV_StopAsked
)
fn UnfoldUV_StopCheck n =
(
    if (mod n 200) == 0 do if UnfoldUV_StopPressed() do throw "stopped with Esc"
)

fn UnfoldUV_V59_ReadFaces uvMod =
(
    local faces = #()
    local total = uvMod.numberPolygons()
    for f = 1 to total do
    (
        UnfoldUV_StopCheck f
        local gs = #()
        local ts = #()
        local n = 0
        try(n = uvMod.numberPointsInFace f)catch(n = 0)
        if n >= 3 do
        (
            for k = 1 to n do
            (
                append gs (uvMod.getVertexGeomIndexFromFace f k)
                append ts (uvMod.getVertexIndexFromFace f k)
            )
        )
        append faces #(gs, ts)
    )
    faces
)

fn UnfoldUV_V59_ReadPositions uvMod faces =
(
    local used = #{}
    for fc in faces do for t in fc[2] do used[t] = true
    local positions = #()
    for t in used do positions[t] = uvMod.getVertexPosition 0 t
    positions
)

-- World positions by Unwrap geometry number, or undefined when the mesh no
-- longer matches the Unwrap. Numbers with gaps are lined up in order, and the
-- surface area must agree either way.
fn UnfoldUV_V59_ReadPoints node faces =
(
    local answer = undefined
    local m = undefined
    try
    (
        m = snapshotAsMesh node
        local used = #{}
        local top = 0
        local low = 1
        for fc in faces do for g in fc[1] do
        (
            if g < low do low = g
            if g > top do top = g
        )
        local nv = getNumVerts m
        local nf = getNumFaces m
        if low >= 1 and top >= 3 and top <= 4 * nv + 1000 do
        (
            for fc in faces do for g in fc[1] do used[g] = true
            local meshArea = 0.0
            local meshUsed = #{}
            for f = 1 to nf do
            (
                local tri = getFace m f
                local a = tri.x as integer
                local b = tri.y as integer
                local c = tri.z as integer
                meshUsed[a] = true
                meshUsed[b] = true
                meshUsed[c] = true
                local pa = getVert m a
                meshArea += 0.5 * (length (cross ((getVert m b) - pa) ((getVert m c) - pa)))
            )
            for attempt = 1 to 2 while answer == undefined do
            (
                local pts = undefined
                if attempt == 1 then
                (
                    if top <= nv do
                    (
                        pts = #()
                        for g in used do pts[g] = getVert m g
                    )
                )
                else if used.numberSet == meshUsed.numberSet then
                (
                    local order = meshUsed as array
                    local rank = 0
                    pts = #()
                    for g in used do
                    (
                        rank += 1
                        pts[g] = getVert m order[rank]
                    )
                )
                if pts != undefined do
                (
                    local flatArea = 0.0
                    local fanArea = 0.0
                    for fc in faces where fc[1].count >= 3 do
                    (
                        local gs = fc[1]
                        local o = pts[gs[1]]
                        local sum = [0.0, 0.0, 0.0]
                        for k = 2 to gs.count - 1 do
                        (
                            local x = cross (pts[gs[k]] - o) (pts[gs[k + 1]] - o)
                            sum += x
                            fanArea += 0.5 * (length x)
                        )
                        flatArea += 0.5 * (length sum)
                    )
                    if (abs (flatArea - meshArea)) <= 0.05 * meshArea or (abs (fanArea - meshArea)) <= 0.05 * meshArea do answer = pts
                )
            )
        )
    )
    catch(answer = undefined)
    if m != undefined do try(delete m)catch()
    answer
)

fn UnfoldUV_V59_Root parent start =
(
    local x = start
    while parent[x] != x do
    (
        parent[x] = parent[parent[x]]
        x = parent[x]
    )
    x
)

-- Piece number of every polygon. Pieces are joined over shared UV edges;
-- byVertex:true also joins pieces that only touch at one shared UV vertex.
fn UnfoldUV_V59_Pieces faces byVertex:false =
(
    local parent = for f = 1 to faces.count collect f
    local seen = #()
    for f = 1 to faces.count do
    (
        local ts = faces[f][2]
        for k = 1 to ts.count do
        (
            local a = ts[k]
            local b = ts[if k == ts.count then 1 else k + 1]
            if byVertex then
            (
                if seen[a] == undefined then seen[a] = f
                else
                (
                    local ra = UnfoldUV_V59_Root parent seen[a]
                    local rb = UnfoldUV_V59_Root parent f
                    if ra != rb do parent[rb] = ra
                )
            )
            else if a != b then
            (
                local lo = if a < b then a else b
                local hi = if a < b then b else a
                if seen[lo] == undefined do seen[lo] = #()
                local list = seen[lo]
                local other = 0
                local i = 1
                while i < list.count and other == 0 do
                (
                    if list[i] == hi do other = list[i + 1]
                    i += 2
                )
                if other == 0 then
                (
                    append list hi
                    append list f
                )
                else
                (
                    local ra = UnfoldUV_V59_Root parent other
                    local rb = UnfoldUV_V59_Root parent f
                    if ra != rb do parent[rb] = ra
                )
            )
        )
    )
    local number = #()
    local pieceOf = #()
    local count = 0
    for f = 1 to faces.count do
    (
        if faces[f][2].count < 3 then pieceOf[f] = 0
        else
        (
            local r = UnfoldUV_V59_Root parent f
            if number[r] == undefined do
            (
                count += 1
                number[r] = count
            )
            pieceOf[f] = number[r]
        )
    )
    #(pieceOf, count)
)

-- Mesh edges where the UVs are cut, as #(low vertex, high vertex).
fn UnfoldUV_V59_CutEdges faces =
(
    local seen = #()
    local cuts = #()
    for fc in faces do
    (
        local gs = fc[1]
        local ts = fc[2]
        for k = 1 to gs.count do
        (
            local k2 = if k == gs.count then 1 else k + 1
            local flip = gs[k] > gs[k2]
            local ga = if flip then gs[k2] else gs[k]
            local gb = if flip then gs[k] else gs[k2]
            local ta = if flip then ts[k2] else ts[k]
            local tb = if flip then ts[k] else ts[k2]
            local found = undefined
            -- A collapsed corner (one vertex twice) is not an edge.
            if ga == gb then found = undefined
            else
            (
            if seen[ga] == undefined do seen[ga] = #()
            for r in seen[ga] while found == undefined do if r[1] == gb do found = r
            if found == undefined then append seen[ga] #(gb, ta, tb, false)
            else if (found[2] != ta or found[3] != tb) and not found[4] then
            (
                found[4] = true
                append cuts #(ga, gb)
            )
            )
        )
    )
    cuts
)

fn UnfoldUV_V59_PointInside px py ring =
(
    local inside = false
    local q = ring[ring.count]
    for p in ring do
    (
        if (p.y > py) != (q.y > py) do
        (
            if px < (q.x - p.x) * (py - p.y) / (q.y - p.y) + p.x do inside = not inside
        )
        q = p
    )
    inside
)

-- Do two polygons cover common ground? Touching edges do not count.
fn UnfoldUV_V59_RingsOverlap ringA ringB =
(
    local hit = false
    for turn = 1 to 2 while not hit do
    (
        local a = if turn == 1 then ringA else ringB
        local b = if turn == 1 then ringB else ringA
        local n = a.count
        local way = 0.0
        for k = 2 to n - 1 do way += (a[k].x - a[1].x) * (a[k + 1].y - a[1].y) - (a[k + 1].x - a[1].x) * (a[k].y - a[1].y)
        for k = 1 to n while not hit do
        (
            -- A point just inside this corner.
            local p = a[k]
            local u = a[if k == 1 then n else k - 1]
            local w = a[if k == n then 1 else k + 1]
            local corner = (p.x - u.x) * (w.y - p.y) - (w.x - p.x) * (p.y - u.y)
            local s = if corner * way >= 0 then 0.02 else -0.02
            hit = UnfoldUV_V59_PointInside (p.x + s * (u.x + w.x - 2.0 * p.x)) (p.y + s * (u.y + w.y - 2.0 * p.y)) b
        )
    )
    if not hit do
    (
        local p1 = ringA[ringA.count]
        for p2 in ringA while not hit do
        (
            local q1 = ringB[ringB.count]
            for q2 in ringB while not hit do
            (
                local rx = p2.x - p1.x
                local ry = p2.y - p1.y
                local sx = q2.x - q1.x
                local sy = q2.y - q1.y
                local d = rx * sy - ry * sx
                if (abs d) > 1e-6 * ((abs (rx * sy)) + (abs (ry * sx))) do
                (
                    local t = ((q1.x - p1.x) * sy - (q1.y - p1.y) * sx) / d
                    local v = ((q1.x - p1.x) * ry - (q1.y - p1.y) * rx) / d
                    if t > 0.02 and t < 0.98 and v > 0.02 and v < 0.98 do hit = true
                )
                q1 = q2
            )
            p1 = p2
        )
    )
    hit
)

-- #(overlapping polygons, true when every pair was looked at).
-- A grid keeps it quick: only polygons in the same small square are compared.
fn UnfoldUV_V59_Overlaps faces positions =
(
    local nf = faces.count
    local x0 = #()
    local y0 = #()
    local x1 = #()
    local y1 = #()
    local left = 1e30
    local low = 1e30
    local right = -1e30
    local high = -1e30
    for f = 1 to nf do
    (
        local a = 1e30
        local b = 1e30
        local c = -1e30
        local d = -1e30
        for t in faces[f][2] do
        (
            local p = positions[t]
            if p.x < a do a = p.x
            if p.y < b do b = p.y
            if p.x > c do c = p.x
            if p.y > d do d = p.y
        )
        x0[f] = a
        y0[f] = b
        x1[f] = c
        y1[f] = d
        if a < left do left = a
        if b < low do low = b
        if c > right do right = c
        if d > high do high = d
    )
    local bad = #{}
    local complete = true
    local span = amax (right - left) (high - low)
    if nf > 0 and span > 0.0 do
    (
        local tiny = span * 1e-5
        local across = (sqrt (nf as float)) as integer + 1
        if across > 160 do across = 160
        local unit = span * 1.0001 / across
        local cells = for i = 1 to across * across collect #()
        for f = 1 to nf where faces[f][2].count >= 3 and x1[f] - x0[f] > tiny and y1[f] - y0[f] > tiny do
        (
            local ca = ((x0[f] - left) / unit) as integer
            local cb = ((x1[f] - left) / unit) as integer
            local ra = ((y0[f] - low) / unit) as integer
            local rb = ((y1[f] - low) / unit) as integer
            for r = ra to rb do for c = ca to cb do append cells[r * across + c + 1] f
        )
        local rings = #()
        local looked = 0
        for cell = 1 to cells.count while complete do
        (
            local list = cells[cell]
            local col = (mod (cell - 1) across) as integer
            local row = (cell - 1) / across
            for i = 1 to list.count - 1 while complete do
            (
                local a = list[i]
                looked += list.count - i
                if looked > 4000000 do complete = false
                for j = i + 1 to list.count while complete do
                (
                    local b = list[j]
                    local ix = if x0[a] > x0[b] then x0[a] else x0[b]
                    local jx = if x1[a] < x1[b] then x1[a] else x1[b]
                    if jx - ix > tiny do
                    (
                        local iy = if y0[a] > y0[b] then y0[a] else y0[b]
                        local jy = if y1[a] < y1[b] then y1[a] else y1[b]
                        -- Each pair is handled once, in the square holding the
                        -- lower left corner of the shared box.
                        if jy - iy > tiny and ((ix - left) / unit) as integer == col and ((iy - low) / unit) as integer == row and not (bad[a] and bad[b]) do
                        (
                            local joined = false
                            for t in faces[a][2] while not joined do if (findItem faces[b][2] t) > 0 do joined = true
                            if not joined do
                            (
                                if rings[a] == undefined do rings[a] = for t in faces[a][2] collect positions[t]
                                if rings[b] == undefined do rings[b] = for t in faces[b][2] collect positions[t]
                                if UnfoldUV_V59_RingsOverlap rings[a] rings[b] do
                                (
                                    bad[a] = true
                                    bad[b] = true
                                )
                            )
                        )
                    )
                )
            )
        )
    )
    #(bad, complete)
)

-- #(flipped, overlapping, stretched, tiny, worst stretch, number of pieces,
--   overlap check complete, pieces, stretch measured)
-- A piece is #(UV area, surface area, low corner, high corner).
fn UnfoldUV_V59_Measure faces positions pts textureSize overlaps:true limit:2.0 =
(
    local grouped = UnfoldUV_V59_Pieces faces
    local pieceOf = grouped[1]
    local count = grouped[2]
    local uvArea = for i = 1 to count collect 0.0
    local netArea = for i = 1 to count collect 0.0
    local realArea = for i = 1 to count collect 0.0
    local lowAt = for i = 1 to count collect [1e30, 1e30, 0.0]
    local highAt = for i = 1 to count collect [-1e30, -1e30, 0.0]
    local signed = #()
    local real = #()
    for f = 1 to faces.count where pieceOf[f] > 0 do
    (
        UnfoldUV_StopCheck f
        local ts = faces[f][2]
        local gs = faces[f][1]
        local p = pieceOf[f]
        local o = positions[ts[1]]
        local s = 0.0
        for k = 2 to ts.count - 1 do
        (
            local a = positions[ts[k]]
            local b = positions[ts[k + 1]]
            s += 0.5 * ((a.x - o.x) * (b.y - o.y) - (b.x - o.x) * (a.y - o.y))
        )
        signed[f] = s
        uvArea[p] += abs s
        netArea[p] += s
        for t in ts do
        (
            local q = positions[t]
            local l = lowAt[p]
            local h = highAt[p]
            lowAt[p] = [amin l.x q.x, amin l.y q.y, 0.0]
            highAt[p] = [amax h.x q.x, amax h.y q.y, 0.0]
        )
        if pts != undefined do
        (
            local c = pts[gs[1]]
            local sum = [0.0, 0.0, 0.0]
            for k = 2 to gs.count - 1 do sum += cross (pts[gs[k]] - c) (pts[gs[k + 1]] - c)
            real[f] = 0.5 * (length sum)
            realArea[p] += real[f]
        )
    )

    local flipped = #{}
    local stretched = #{}
    local small = #{}
    local worst = 1.0
    for f = 1 to faces.count where pieceOf[f] > 0 do
    (
        UnfoldUV_StopCheck f
        local p = pieceOf[f]
        local size = highAt[p] - lowAt[p]
        if (amax size.x size.y) * textureSize < 4.0 and (pts == undefined or realArea[p] > 0.0) do small[f] = true
        if netArea[p] < 0.0 then flipped[f] = true
        else if signed[f] < 0.0 then
        (
            local fair = if pts != undefined and realArea[p] > 0.0 then real[f] * uvArea[p] / realArea[p] else 0.0
            if -signed[f] > 0.001 * fair and -signed[f] > 1e-6 * uvArea[p] do flipped[f] = true
        )

        if pts != undefined and real[f] > 1e-9 * realArea[p] do
        (
            local gs = faces[f][1]
            local ts = faces[f][2]
            local base = pts[gs[1]]
            local o = positions[ts[1]]
            local facing = [0.0, 0.0, 0.0]
            for k = 2 to gs.count - 1 do facing += cross (pts[gs[k]] - base) (pts[gs[k + 1]] - base)
            local scaleNow = sqrt ((amax uvArea[p] 1e-30) / realArea[p])
            -- Both triangles of a quad; a larger flat polygon has one mapping,
            -- so its largest triangle is enough.
            local first = 2
            local last = gs.count - 1
            if gs.count > 4 do
            (
                local most = -1.0
                for k = 2 to gs.count - 1 do
                (
                    local x = length (cross (pts[gs[k]] - base) (pts[gs[k + 1]] - base))
                    if x > most do
                    (
                        most = x
                        first = k
                    )
                )
                last = first
            )
            for k = first to last do
            (
                local e = pts[gs[k]] - base
                local d = pts[gs[k + 1]] - base
                local l = length e
                local up = cross e d
                local y = if l > 0.0 then (length up) / l else 0.0
                if l > 0.0 and y > 0.0005 * l and l > 0.0005 * y do
                (
                    if (dot up facing) < 0.0 do y = -y
                    local x = (dot d e) / l
                    local ua = (positions[ts[k]] - o) / l
                    local ub = ((positions[ts[k + 1]] - o) - ua * x) / y
                    local aa = ua.x * ua.x + ua.y * ua.y
                    local bb = ub.x * ub.x + ub.y * ub.y
                    local ab = ua.x * ub.x + ua.y * ub.y
                    local root = sqrt ((aa - bb) * (aa - bb) + 4.0 * ab * ab)
                    local most = sqrt (0.5 * (aa + bb + root))
                    local least = sqrt (amax 0.0 (0.5 * (aa + bb - root)))
                    local value = most / scaleNow
                    local other = if least > scaleNow * 0.001 then scaleNow / least else 999.0
                    if other > value do value = other
                    -- Pulled further one way than the other, whatever its size.
                    other = if least > most * 0.001 then most / least else 999.0
                    if other > value do value = other
                    if value > 999.0 do value = 999.0
                    if value > worst do worst = value
                    if value > limit do stretched[f] = true
                )
            )
        )
    )
    local crossing = if overlaps then UnfoldUV_V59_Overlaps faces positions else #(#{}, true)
    #(flipped, crossing[1], stretched, small, worst, count, crossing[2],
      (for i = 1 to count collect #(uvArea[i], realArea[i], lowAt[i], highAt[i])), (pts != undefined))
)

fn UnfoldUV_V59_TextureSize =
(
    local size = 2048
    try(size = amax rol_UnfoldUV_Density.spn_textureWidth.value rol_UnfoldUV_Density.spn_textureHeight.value)
    catch
    (
        try
        (
            local w = (getINISetting ((getDir #plugcfg) + "\\UnfoldUV.ini") "PixelDensity" "Width") as integer
            local h = (getINISetting ((getDir #plugcfg) + "\\UnfoldUV.ini") "PixelDensity" "Height") as integer
            if w != undefined and h != undefined do size = amax w h
        )
        catch(size = 2048)
    )
    if size == undefined or size < 16 do size = 2048
    size
)

-- Select one kind of problem (1 flipped, 2 overlapping, 3 stretched, 4 tiny, 5 all).
fn UnfoldUV_V59_SelectProblem which =
(
    local ok = false
    local last = UnfoldUV_V59_Last
    if last != undefined and isValidNode last[1] do
    (
        try
        (
            if selection.count != 1 or selection[1] != last[1] do select last[1]
            local current = undefined
            try(current = modPanel.getCurrentObject())catch(current = undefined)
            if current == undefined or (current != last[2] and classOf current != Unwrap_UVW) do
            (
                try(setCommandPanelTaskMode #modify)catch()
                try(modPanel.setCurrentObject last[2])catch()
            )
            local uvMod = last[2]
            if uvMod.numberPolygons() == last[4] do
            (
                local r = last[3]
                local faces = if which == 5 then r[1] + r[2] + r[3] + r[4] else copy r[which]
                uvMod.setTVSubObjectMode 3
                try(uvMod.setTVElementMode false)catch()
                uvMod.selectFaces faces
                try(uvMod.fitselected())catch()
                try(uvMod.invalidateView())catch()
                try(redrawViews())catch()
                ok = true
            )
        )
        catch(ok = false)
    )
    ok
)

fn RotateUV_Open =
(
    global rol_RotateUV
    global rol_UnfoldUV_Stitch
    global rol_UnfoldUV_Density
    global rol_UnfoldUV_Check
    global rol_UnfoldUV_Report
    try(destroyDialog rol_UnfoldUV_Stitch)catch()
    try(destroyDialog rol_UnfoldUV_Density)catch()
    try(destroyDialog rol_UnfoldUV_Check)catch()
    try(destroyDialog rol_UnfoldUV_Report)catch()

    -- Do not display this tool while 3ds Max loads its startup scripts.
    if ((getMaxscriptStartupState #stdScriptsLoading) or (getMaxscriptStartupState #startupScriptsLoading)) do return false

    -- Dockable CUI dialogs must be unregistered before destroyDialog.
    try(if rol_RotateUV != undefined and rol_RotateUV.dialogBar do cui.UnRegisterDialogBar rol_RotateUV)catch()
    try(destroyDialog rol_RotateUV)catch()

    rollout rol_RotateUV "Unfold UV 5.9.5"
    (
        local uv = undefined
        local capturedNode = undefined
        local capturedEdges = #{}
        local referenceEdges = #()
        local capturedTopologyIslands = #()
        local capturedSelectionData = undefined
        local capturedMode = 1
        local isBusy = false
        local seamSuggestedUVEdges = #{}
        local seamSuggestedGeomPairs = #()
        local seamAnalysisValid = false
        local seamAnalysisNode = undefined
        local seamAnalysisFaceCount = 0
        local seamTargetFaces = #{}
        -- Native worker seam-to-UVW coverage contract (V4.0.4).
        local seamMapGeomMatches = 0
        local seamMapExpectedTVPairs = 0
        local seamMapFoundTVPairs = 0
        -- Fast Auto Seam: UV topology seen by the last search, so Apply can
        -- reuse that result when nothing changed in between.
        local seamCacheLoops = undefined
        local seamCacheTVVerts = #{}
        -- Edge selection that was already there when Analyse ran. It is a
        -- leftover, not a custom seam, unless the user changes it.
        local seamLeftoverEdges = undefined
        -- What the user last saw selected: the previewed proposal, or every
        -- seam after Create. Edits are measured against this.
        local seamShownEdges = undefined
        local seamShownLoops = undefined
        local seamShownNode = undefined
        local seamShownNative = #{}
        local seamShownPending = false
        local seamHasCustom = false
        local v58ActiveProjection = 0
        -- V5.9: while Auto UV runs, reasons are collected instead of shown.
        local autoRunning = false
        local quietMode = false
        local quietReason = ""
        local settingsSaved = ""
        local settingsSeen = ""

        ----------------------------------------------------------------------
        -- UI - Vertical Micro Compact 2-Column Strip (layout only)
        ----------------------------------------------------------------------
        groupBox grp_auto "Auto" pos:[0,0] width:115 height:45
        button btn_autoUV "Auto UV" pos:[5,15] width:51 height:24 tooltip:"Auto UV"
        button btn_uvCheck "Check" pos:[59,15] width:51 height:24 tooltip:"UV Check"

        groupBox grp_mode "Mode" pos:[0,45] width:115 height:52
        radioButtons rb_workMode "" labels:#("Auto", "Manual") default:1 columns:2 pos:[1,58] width:84
        checkButton chk_capture "Capture" pos:[20,77] width:72 height:16 highlightColor:(color 55 150 70) tooltip:"Capture"
        button btn_help "?" pos:[92,783] width:20 height:16 tooltip:"Help"

        groupBox grp_presets "Rotation" pos:[0,97] width:115 height:104
        button btn_m90 "-90" pos:[26,114] width:30 height:24 tooltip:"Rotate -90"
        button btn_p90 "+90" pos:[60,114] width:30 height:24 tooltip:"Rotate +90"
        button btn_m45 "-45" pos:[26,142] width:30 height:24 tooltip:"Rotate -45"
        button btn_p45 "+45" pos:[60,142] width:30 height:24 tooltip:"Rotate +45"
        button btn_customAngle "ANG" pos:[26,170] width:30 height:24 tooltip:"Custom Angle"
        spinner spn_customAngle "" pos:[40,173] width:57 fieldWidth:30 range:[-360.0,360.0,15.0] type:#float scale:1.0 tooltip:"Custom Angle"

        groupBox grp_align "Align-Orient" pos:[0,203] width:115 height:98
        button btn_alignHoriz "" pos:[26,220] width:30 height:24 tooltip:"H-Orient"
        button btn_alignVert "" pos:[60,220] width:30 height:24 tooltip:"V-Orient"
        button btn_alignBottom "B" pos:[26,248] width:30 height:24 tooltip:"Bottom Align"
        button btn_alignTop "T" pos:[60,248] width:30 height:24 tooltip:"Top Align"
        button btn_alignLeft "L" pos:[26,276] width:30 height:21 tooltip:"Left Align"
        button btn_alignRight "R" pos:[60,276] width:30 height:21 tooltip:"Right Align"

        groupBox grp_arrange "Arrange" pos:[0,303] width:115 height:98
        button btn_arrangeHoriz "" pos:[26,320] width:30 height:24 tooltip:"H-Row"
        button btn_arrangeVert "" pos:[60,320] width:30 height:24 tooltip:"V-Column"
        button btn_compactH "" pos:[26,348] width:30 height:24 tooltip:"Compact Block-H"
        button btn_compactV "" pos:[60,348] width:30 height:24 tooltip:"Pack Together"
        button btn_rescaleNow "" pos:[26,376] width:30 height:21 tooltip:"Rescale"
        button btn_pixelDensity "PX" pos:[60,376] width:30 height:21 tooltip:"Pixel Density"

        groupBox grp_options "Options" pos:[0,403] width:115 height:72
        checkbox cb_arrRotate "" pos:[10,420] width:14 height:14 checked:true tooltip:"Rotate"
        dotNetControl lbl_optRotate "System.Windows.Forms.Label" pos:[24,418] width:31 height:15
        checkbox cb_arrRescale "" pos:[57,420] width:14 height:14 checked:false tooltip:"Rescale"
        dotNetControl lbl_optRescale "System.Windows.Forms.Label" pos:[71,418] width:35 height:15
        checkbox cb_fillGaps "" pos:[10,439] width:14 height:14 checked:true tooltip:"Fill Gaps"
        dotNetControl lbl_optFillGaps "System.Windows.Forms.Label" pos:[24,437] width:46 height:15
        spinner spn_spacing "Space:" pos:[-10,456] width:94 fieldWidth:30 range:[0.0,100.0,0.01] type:#float scale:0.001 tooltip:"Space"

        groupBox grp_unfold "Seam-Unfold" pos:[0,477] width:115 height:126
        button btn_seamAnalyze "" pos:[26,494] width:30 height:24 tooltip:"Analyse Auto Seam"
        button btn_seamPreview "" pos:[60,494] width:30 height:24 tooltip:"Preview Auto Seam"
        button btn_seamApply "" pos:[26,522] width:30 height:24 tooltip:"Create Auto Seam"
        button btn_unfold "" pos:[60,522] width:30 height:24 tooltip:"Unfold Seam"
        button btn_optimize "" pos:[26,550] width:30 height:24 tooltip:"Island Relaxation"
        button btn_straightenUV "" pos:[60,550] width:30 height:24 tooltip:"Straighten UV"
        button btn_straightenShell "" pos:[26,578] width:30 height:21 tooltip:"Straighten Shell"
        button btn_stitchTools "S" pos:[60,578] width:30 height:21 tooltip:"Stitch Tools"


        -- V5.8 - native Unwrap UVW projection modes (gold check-buttons).
        groupBox grp_uvProjection "UV Projection" pos:[0,605] width:115 height:79
        checkButton btn_projPlanar "PL" pos:[26,622] width:30 height:24 highlightColor:(color 255 189 25) tooltip:"Planar Projection"
        checkButton btn_projCylinder "CY" pos:[60,622] width:30 height:24 highlightColor:(color 255 189 25) tooltip:"Cylindrical Projection"
        checkButton btn_projSphere "SP" pos:[26,650] width:30 height:24 highlightColor:(color 255 189 25) tooltip:"Spherical Projection"
        checkButton btn_projBox "BX" pos:[60,650] width:30 height:24 highlightColor:(color 255 189 25) tooltip:"Box Projection"

        -- V5.8 - three native UV sub-object modes and native UV Element option.
        groupBox grp_uvSelection "Selection" pos:[0,686] width:115 height:79
        checkButton btn_selVertex "V" pos:[26,703] width:30 height:24 highlightColor:(color 255 189 25) tooltip:"Vertex"
        checkButton btn_selEdge "E" pos:[60,703] width:30 height:24 highlightColor:(color 255 189 25) tooltip:"Edge"
        checkButton btn_selFace "F" pos:[26,731] width:30 height:24 highlightColor:(color 255 189 25) tooltip:"Face"
        checkButton btn_selElement "EL" pos:[60,731] width:30 height:24 highlightColor:(color 255 189 25) tooltip:"Element"
        timer tmr_selectionSync "" interval:250 active:true

        dotNetControl lbl_status "System.Windows.Forms.Label" pos:[6,771] width:82 height:14
        dotNetControl lbl_credit "System.Windows.Forms.Label" pos:[6,785] width:82 height:13

        ----------------------------------------------------------------------
        -- Helpers
        ----------------------------------------------------------------------
        fn setupBoundAlignIcons =
        (
            local iconFile = ""
            local maskFile = ""
            if RotateUV_SourceDir != undefined and RotateUV_SourceDir != "" do
            (
                iconFile = RotateUV_SourceDir + "RotateUV_AlignBounds.png"
                maskFile = RotateUV_SourceDir + "RotateUV_AlignBounds_Mask.png"
            )

            if iconFile == "" or maskFile == "" or not doesFileExist iconFile or not doesFileExist maskFile do
            (
                local roots = #(
                    (getDir #userScripts),
                    (getDir #scripts),
                    ((getDir #userScripts) + "\\UnfoldUV"),
                    ((getDir #scripts) + "\\UnfoldUV")
                )
                for root in roots while (iconFile == "" or maskFile == "" or not doesFileExist iconFile or not doesFileExist maskFile) do
                (
                    local i = root + "\\RotateUV_AlignBounds.png"
                    local m = root + "\\RotateUV_AlignBounds_Mask.png"
                    if doesFileExist i and doesFileExist m do
                    (
                        iconFile = i
                        maskFile = m
                    )
                )
            )

            if iconFile != "" and maskFile != "" and doesFileExist iconFile and doesFileExist maskFile do
            (
                btn_alignBottom.images = #(iconFile, maskFile, 4, 1, 1, 1, 1, false, false)
                btn_alignTop.images = #(iconFile, maskFile, 4, 2, 2, 2, 2, false, false)
                btn_alignLeft.images = #(iconFile, maskFile, 4, 3, 3, 3, 3, false, false)
                btn_alignRight.images = #(iconFile, maskFile, 4, 4, 4, 4, 4, false, false)
            )
        )

        fn setupCompactHIcon =
        (
            local iconFile = ""
            local maskFile = ""

            if RotateUV_SourceDir != undefined and RotateUV_SourceDir != "" do
            (
                iconFile = RotateUV_SourceDir + "UnfoldUV_CompactH.png"
                maskFile = RotateUV_SourceDir + "UnfoldUV_CompactH_Mask.png"
            )

            if iconFile == "" or maskFile == "" or not doesFileExist iconFile or not doesFileExist maskFile do
            (
                local roots = #(
                    (getDir #userScripts),
                    (getDir #scripts),
                    ((getDir #userScripts) + "\\UnfoldUV"),
                    ((getDir #scripts) + "\\UnfoldUV")
                )
                for root in roots while (iconFile == "" or maskFile == "" or not doesFileExist iconFile or not doesFileExist maskFile) do
                (
                    local i = root + "\\UnfoldUV_CompactH.png"
                    local m = root + "\\UnfoldUV_CompactH_Mask.png"
                    if doesFileExist i and doesFileExist m do
                    (
                        iconFile = i
                        maskFile = m
                    )
                )
            )

            if iconFile != "" and maskFile != "" and doesFileExist iconFile and doesFileExist maskFile do
                btn_compactH.images = #(iconFile, maskFile, 1, 1, 1, 1, 1, false, false)
        )

        -- V5.1 appearance only: original new align/stitch artwork + exact uploaded
        -- Pack Together and Rescale PNGs. Do not change connected commands.
        fn setupV51Icons =
        (
            local iconFile = UnfoldUV_V51_FindAsset "UnfoldUV_V51_Align.png"
            local maskFile = UnfoldUV_V51_FindAsset "UnfoldUV_V51_Align_Mask.png"
            if iconFile != "" and maskFile != "" do
            (
                btn_alignLeft.images   = #(iconFile, maskFile, 4, 1, 1, 1, 1, false, false)
                btn_alignRight.images  = #(iconFile, maskFile, 4, 2, 2, 2, 2, false, false)
                btn_alignTop.images    = #(iconFile, maskFile, 4, 3, 3, 3, 3, false, false)
                btn_alignBottom.images = #(iconFile, maskFile, 4, 4, 4, 4, 4, false, false)
            )
            iconFile = UnfoldUV_V51_FindAsset "UnfoldUV_PackTogether_Original.png"
            maskFile = UnfoldUV_V51_FindAsset "UnfoldUV_PackTogether_Original_Mask.png"
            if iconFile != "" and maskFile != "" do
                btn_compactV.images = #(iconFile, maskFile, 1, 1, 1, 1, 1, false, false)
            iconFile = UnfoldUV_V51_FindAsset "UnfoldUV_Rescale_Original.png"
            maskFile = UnfoldUV_V51_FindAsset "UnfoldUV_Rescale_Original_Mask.png"
            if iconFile != "" and maskFile != "" do
                btn_rescaleNow.images = #(iconFile, maskFile, 1, 1, 1, 1, 1, false, false)
            iconFile = UnfoldUV_V51_FindAsset "UnfoldUV_V51_Stitch.png"
            maskFile = UnfoldUV_V51_FindAsset "UnfoldUV_V51_Stitch_Mask.png"
            if iconFile != "" and maskFile != "" do
                btn_stitchTools.images = #(iconFile, maskFile, 4, 1, 1, 1, 1, false, false)
        )

        -- V5.3 GOLD THEME: visual-only replacement for built-in cyan icon assets.
        -- Tool handlers, icon positions, layout, PX density and underlying algorithms unchanged.
        fn setupGoldThemeIcons =
        (
            local iconFile = UnfoldUV_V51_FindAsset "UnfoldUV_Yellow_Tools.png"
            local maskFile = UnfoldUV_V51_FindAsset "UnfoldUV_Yellow_Tools_Mask.png"
            if iconFile != "" and maskFile != "" do
            (
                btn_alignHoriz.images = #(iconFile, maskFile, 30, 3, 3, 3, 3, false, false)
                btn_alignVert.images = #(iconFile, maskFile, 30, 4, 4, 4, 4, false, false)
                btn_arrangeHoriz.images = #(iconFile, maskFile, 30, 5, 5, 5, 5, false, false)
                btn_arrangeVert.images = #(iconFile, maskFile, 30, 6, 6, 6, 6, false, false)
                btn_pixelDensity.images = #(iconFile, maskFile, 30, 14, 14, 14, 14, false, false)
            )
        )

        -- V5.5: functional seam/unfold icon art (seven 24px frames).
        -- Icons only: all seam/unfold/straighten handlers and solvers remain unchanged.
        fn setupV55SeamUnfoldIcons =
        (
            local iconFile = UnfoldUV_V51_FindAsset "UnfoldUV_V55_SeamUnfold.png"
            local maskFile = UnfoldUV_V51_FindAsset "UnfoldUV_V55_SeamUnfold_Mask.png"
            if iconFile != "" and maskFile != "" do
            (
                btn_seamAnalyze.images = #(iconFile, maskFile, 7, 1, 1, 1, 1, false, false)
                btn_seamPreview.images = #(iconFile, maskFile, 7, 2, 2, 2, 2, false, false)
                btn_seamApply.images = #(iconFile, maskFile, 7, 3, 3, 3, 3, false, false)
                btn_unfold.images = #(iconFile, maskFile, 7, 4, 4, 4, 4, false, false)
                btn_optimize.images = #(iconFile, maskFile, 7, 5, 5, 5, 5, false, false)
                btn_straightenUV.images = #(iconFile, maskFile, 7, 6, 6, 6, 6, false, false)
                btn_straightenShell.images = #(iconFile, maskFile, 7, 7, 7, 7, 7, false, false)
            )
        )

        -- Custom angle symbol: an original gold protractor icon (one 24px frame).
        fn setupV57CustomAngleIcon =
        (
            local iconFile = UnfoldUV_V51_FindAsset "UnfoldUV_V57_CustomAngle.png"
            local maskFile = UnfoldUV_V51_FindAsset "UnfoldUV_V57_CustomAngle_Mask.png"
            if iconFile != "" and maskFile != "" do
                btn_customAngle.images = #(iconFile, maskFile, 1, 1, 1, 1, 1, false, false)
        )

        fn setStatus txt =
        (
            lbl_status.text = txt
        )

        fn tellUser txt title:"Unfold UV" =
        (
            if UnfoldUV_StopAsked then quietReason = "stopped with Esc"
            else if quietMode then quietReason = txt
            else
            (
                -- No window: the line goes under the viewports and to the Listener.
                local parts = filterString txt "\r\n"
                local line = ""
                for p in parts while line.count < 120 do line += (if line == "" then "" else " ") + p
                format "[Unfold UV] %: %\n" title line
                try(displayTempPrompt ("Unfold UV: " + line) 8000)catch()
                setStatus line
            )
        )

        -- Runs a command so that Esc stops it cleanly. Max's own Esc is off
        -- meanwhile: it would cut the script off half way and leave the tool stuck.
        fn runStoppable action =
        (
            UnfoldUV_StopAsked = false
            local oldEscape = true
            try(oldEscape = escapeEnable)catch()
            try(escapeEnable = false)catch()
            local result = false
            try(result = action())
            catch
            (
                format "[Unfold UV] stopped: %\n" (getCurrentException())
                isBusy = false
                quietMode = false
                autoRunning = false
            )
            try(escapeEnable = oldEscape)catch()
            if UnfoldUV_StopAsked do
            (
                format "[Unfold UV] Stopped with Esc.\n"
                try(displayTempPrompt "Unfold UV: stopped with Esc." 5000)catch()
                setStatus "Stopped."
            )
            result
        )

        fn clearCapture updateButton:true =
        (
            capturedNode = undefined
            capturedEdges = #{}
            referenceEdges = #()
            capturedTopologyIslands = #()
            capturedSelectionData = undefined
            capturedMode = rb_workMode.state
            if updateButton do chk_capture.state = false
            chk_capture.text = "Capture"
        )

        fn firstBit ba =
        (
            local a = ba as array
            if a.count > 0 then a[1] else undefined
        )

        fn resolveUnwrap =
        (
            local currentMod = undefined
            local found = undefined

            try(currentMod = modPanel.getCurrentObject())catch(currentMod = undefined)
            if currentMod != undefined and (classOf currentMod == Unwrap_UVW) then
            (
                found = currentMod
            )
            else if selection.count == 1 then
            (
                for m in selection[1].modifiers while found == undefined do
                (
                    if classOf m == Unwrap_UVW do found = m
                )

                if found != undefined do
                (
                    try(max modify mode)catch()
                    try(modPanel.setCurrentObject found)catch()
                )
            )
            found
        )

        fn ensureUnwrapReady =
        (
            if uv == undefined do uv = resolveUnwrap()
            if uv == undefined then
            (
                setStatus "No Unwrap UVW modifier found."
                tellUser "Select one object with an Unwrap UVW modifier, then try again." title:"Unfold UV"
                false
            )
            else
            (
                local currentMod = undefined
                try(currentMod = modPanel.getCurrentObject())catch(currentMod = undefined)
                if currentMod != uv do
                (
                    try(max modify mode)catch()
                    try(modPanel.setCurrentObject uv)catch()
                )
                true
            )
        )

        fn captureStillValid =
        (
            if not chk_capture.state then
            (
                setStatus "Capture UV islands first."
                false
            )
            else if uv == undefined then
            (
                setStatus "Capture is empty - capture again."
                clearCapture()
                false
            )
            else if capturedMode == 1 and capturedTopologyIslands.count == 0 then
            (
                setStatus "Auto capture is empty - capture again."
                clearCapture()
                false
            )
            else if capturedMode == 2 and referenceEdges.count == 0 then
            (
                setStatus "Manual capture is empty - capture again."
                clearCapture()
                false
            )
            else if capturedNode != undefined and not isValidNode capturedNode then
            (
                setStatus "Captured object is no longer valid."
                clearCapture()
                false
            )
            else
            (
                local currentMod = undefined
                try(currentMod = modPanel.getCurrentObject())catch(currentMod = undefined)
                if currentMod != uv then
                (
                    setStatus "Modifier changed - Capture Islands again."
                    false
                )
                else true
            )
        )

        fn getEdgeVerts edgeBA =
        (
            local result = #()
            try
            (
                uv.selectEdges edgeBA
                uv.edgeToVertSelect()
                result = uv.getSelectedVertices() as array
            )
            catch(result = #())
            result
        )

        fn getEdgePoints edgeBA =
        (
            local verts = getEdgeVerts edgeBA
            if verts.count < 2 then undefined
            else
            (
                local p1 = undefined
                local p2 = undefined
                try
                (
                    p1 = uv.getVertexPosition 0 verts[1]
                    p2 = uv.getVertexPosition 0 verts[2]
                )
                catch
                (
                    p1 = undefined
                    p2 = undefined
                )
                if p1 == undefined or p2 == undefined then undefined else #(p1,p2)
            )
        )

        -- Manual operations use the selected/reference edge center.
        -- Auto topology operations use each island center (see topologyPivot).
        fn getPivot edgeBA =
        (
            local pts = getEdgePoints edgeBA
            if pts == undefined then undefined else ((pts[1] + pts[2]) / 2.0)
        )

        fn suspendAngleSnap =
        (
            local state = undefined
            try
            (
                if isProperty snapMode #angleSnapActive do
                (
                    state = snapMode.angleSnapActive
                    snapMode.angleSnapActive = false
                )
            )
            catch(state = undefined)
            state
        )

        fn restoreAngleSnap state =
        (
            if state != undefined do
            (
                try(snapMode.angleSnapActive = state)catch()
            )
        )

        fn rotateIsland edgeBA angleRad =
        (
            local pivot = getPivot edgeBA
            if pivot == undefined then false
            else
            (
                local snapState = suspendAngleSnap()
                local ok = true
                try
                (
                    uv.selectEdges edgeBA
                    uv.selectElement()
                    uv.RotateSelected angleRad [pivot.x,pivot.y,0]
                )
                catch(ok = false)
                restoreAngleSnap snapState
                ok
            )
        )

        fn normalizeAxisAngle a =
        (
            local n = a
            while n > 90.0 do n -= 180.0
            while n < -90.0 do n += 180.0
            n
        )

        fn alignIsland edgeBA axisMode =
        (
            local pts = getEdgePoints edgeBA
            if pts == undefined then false
            else
            (
                local p1 = pts[1]
                local p2 = pts[2]
                local dx = p2.x - p1.x
                local dy = p2.y - p1.y
                if (abs dx < 0.0000001 and abs dy < 0.0000001) then false
                else
                (
                    local currentAngle = atan2 dy dx
                    local correction = 0.0
                    if axisMode == #horizontal then
                    (
                        correction = -(normalizeAxisAngle currentAngle)
                    )
                    else
                    (
                        correction = -(normalizeAxisAngle (currentAngle - 90.0))
                    )
                    rotateIsland edgeBA (degToRad correction)
                )
            )
        )

        fn getIslandPoints edgeSet =
        (
            local points = #()
            try
            (
                uv.selectEdges edgeSet
                uv.edgeToVertSelect()
                local verts = uv.getSelectedVertices() as array
                for v in verts do append points (uv.getVertexPosition 0 v)
            )
            catch(points = #())
            points
        )

        fn compactBBoxScore points angleDeg =
        (
            if points.count < 2 then undefined
            else
            (
                local c = cos angleDeg
                local sn = sin angleDeg
                local minX = 1e30
                local minY = 1e30
                local maxX = -1e30
                local maxY = -1e30

                for p in points do
                (
                    local x = (p.x * c) - (p.y * sn)
                    local y = (p.x * sn) + (p.y * c)
                    if x < minX do minX = x
                    if x > maxX do maxX = x
                    if y < minY do minY = y
                    if y > maxY do maxY = y
                )

                local w = maxX - minX
                local h = maxY - minY
                local area = w * h
                local maxDim = if w > h then w else h
                #(area, maxDim, w, h)
            )
        )

        fn bestCompactEdge islandEdges axisMode =
        (
            local islandPoints = getIslandPoints islandEdges
            if islandPoints.count < 2 then undefined
            else
            (
                local bestEdge = undefined
                local bestCorrection = 0.0
                local bestArea = 1e30
                local bestMaxDim = 1e30
                local bestLength = -1.0
                local bestTurn = 1e30
                local testedAngles = #()

                for edgeID in (islandEdges as array) do
                (
                    local edgeBA = #{edgeID}
                    local pts = getEdgePoints edgeBA
                    if pts != undefined do
                    (
                        local dx = pts[2].x - pts[1].x
                        local dy = pts[2].y - pts[1].y
                        local edgeLen = sqrt((dx*dx) + (dy*dy))
                        if edgeLen > 0.0000001 do
                        (
                            local edgeAngle = atan2 dy dx
                            local baseCorrection = -(normalizeAxisAngle edgeAngle)
                            local correction = if axisMode == #horizontal then baseCorrection else (baseCorrection + 90.0)

                            -- Parallel / near-parallel edges lead to the same compact test.
                            -- Quantize to 0.25 degree so dense shells do not repeat work.
                            local canonical = normalizeAxisAngle baseCorrection
                            local key = (floor((canonical / 0.25) + 0.5)) as integer

                            if (findItem testedAngles key) == 0 do
                            (
                                append testedAngles key
                                local score = compactBBoxScore islandPoints correction
                                if score != undefined do
                                (
                                    local area = score[1]
                                    local maxDim = score[2]
                                    local turn = abs(normalizeAxisAngle correction)
                                    local eps = 0.00000001

                                    local better = false
                                    if area < (bestArea - eps) then
                                        better = true
                                    else if abs(area - bestArea) <= eps then
                                    (
                                        if maxDim < (bestMaxDim - eps) then
                                            better = true
                                        else if abs(maxDim - bestMaxDim) <= eps then
                                        (
                                            if edgeLen > (bestLength + eps) then
                                                better = true
                                            else if abs(edgeLen - bestLength) <= eps and turn < bestTurn do
                                                better = true
                                        )
                                    )

                                    if better do
                                    (
                                        bestArea = area
                                        bestMaxDim = maxDim
                                        bestLength = edgeLen
                                        bestTurn = turn
                                        bestEdge = edgeBA
                                        bestCorrection = correction
                                    )
                                )
                            )
                        )
                    )
                )

                if bestEdge == undefined then undefined else #(bestEdge, bestCorrection, bestArea)
            )
        )

        fn buildIslandEdgeSets selectedEdges =
        (
            local islands = #()
            local remaining = copy selectedEdges
            local safety = 0

            while not remaining.isEmpty and safety < 100000 do
            (
                safety += 1
                local seedID = firstBit remaining
                if seedID == undefined then
                    remaining = #{}
                else
                (
                    local seedBA = #{seedID}
                    local islandEdges = undefined
                    try
                    (
                        uv.selectEdges seedBA
                        uv.selectElement()
                        islandEdges = uv.getSelectedEdges()
                    )
                    catch(islandEdges = undefined)

                    if islandEdges == undefined or islandEdges.isEmpty then
                        remaining[seedID] = false
                    else
                    (
                        append islands (copy islandEdges)
                        remaining = remaining - islandEdges
                    )
                )
            )
            islands
        )

        fn alignIslandCompact islandEdges axisMode =
        (
            local best = bestCompactEdge islandEdges axisMode
            if best == undefined then false
            else rotateIsland best[1] (degToRad best[2])
        )

        fn longestEdgeFrom edgeSet =
        (
            local edgeArray = edgeSet as array
            local bestID = undefined
            local bestLength = -1.0

            for edgeID in edgeArray do
            (
                local edgeBA = #{edgeID}
                local pts = getEdgePoints edgeBA
                if pts != undefined do
                (
                    local d = distance pts[1] pts[2]
                    if d > bestLength do
                    (
                        bestLength = d
                        bestID = edgeID
                    )
                )
            )

            if bestID == undefined then undefined else #{bestID}
        )

        fn buildReferenceEdges mode =
        (
            referenceEdges = #()
            local originalSelection = undefined
            try(originalSelection = uv.getSelectedEdges())catch(originalSelection = undefined)

            if originalSelection == undefined or originalSelection.isEmpty then false
            else
            (
                capturedEdges = copy originalSelection
                local remainingSeeds = copy originalSelection
                local failed = false

                while not remainingSeeds.isEmpty and not failed do
                (
                    local seedID = firstBit remainingSeeds
                    if seedID == undefined then
                    (
                        failed = true
                    )
                    else
                    (
                        local seedBA = #{seedID}
                        local islandEdges = undefined
                        try
                        (
                            uv.selectEdges seedBA
                            uv.selectElement()
                            islandEdges = uv.getSelectedEdges()
                        )
                        catch(islandEdges = undefined)

                        if islandEdges == undefined or islandEdges.isEmpty then
                        (
                            failed = true
                        )
                        else
                        (
                            local ref = undefined
                            if mode == 1 then
                                ref = longestEdgeFrom islandEdges
                            else
                                ref = seedBA

                            if ref != undefined do append referenceEdges ref
                            remainingSeeds = remainingSeeds - islandEdges
                        )
                    )
                )

                try(uv.selectEdges capturedEdges)catch()
                (referenceEdges.count > 0 and not failed)
            )
        )

        fn buildDirectReferenceEdges selectedEdges =
        (
            local directRefs = #()
            local remaining = copy selectedEdges
            local safety = 0

            while not remaining.isEmpty and safety < 100000 do
            (
                safety += 1
                local seedID = firstBit remaining
                if seedID == undefined then
                (
                    remaining = #{}
                )
                else
                (
                    local seedBA = #{seedID}
                    local islandEdges = undefined
                    try
                    (
                        uv.selectEdges seedBA
                        uv.selectElement()
                        islandEdges = uv.getSelectedEdges()
                    )
                    catch(islandEdges = undefined)

                    if islandEdges == undefined or islandEdges.isEmpty then
                    (
                        remaining[seedID] = false
                    )
                    else
                    (
                        append directRefs seedBA
                        remaining = remaining - islandEdges
                    )
                )
            )
            directRefs
        )


        fn getCurrentSelectionAsVertices =
        (
            /*
                ACTIVE UV SELECTION RULE
                ------------------------
                The ACTIVE UV sub-object mode defines the processing set.
                This prevents stale selections stored in the other UV modes from
                unexpectedly pulling unrelated shells into Auto Align/Arrange.

                Vertex mode -> selected TV vertices
                Edge mode   -> vertices touched by selected UV edges
                Face mode   -> vertices touched by selected UV faces/elements

                The original selections in all modes are restored afterwards.
                If seedVerts is empty, callers may deliberately fall back to ALL
                UV shells.
            */
            local subMode = 0
            local savedVerts = #{}
            local savedEdges = #{}
            local savedFaces = #{}
            local seedVerts = #{}
            local tempVerts = #{}

            try(subMode = uv.getTVSubObjectMode())catch(subMode = 0)
            try(savedVerts = copy (uv.getSelectedVertices()))catch(savedVerts = #{})
            try(savedEdges = copy (uv.getSelectedEdges()))catch(savedEdges = #{})
            try(savedFaces = copy (uv.getSelectedFaces()))catch(savedFaces = #{})

            case subMode of
            (
                1:
                (
                    seedVerts = copy savedVerts
                )
                2:
                (
                    if not savedEdges.isEmpty do
                    (
                        try
                        (
                            uv.setTVSubObjectMode 2
                            uv.selectEdges savedEdges
                            uv.edgeToVertSelect()
                            tempVerts = copy (uv.getSelectedVertices())
                            seedVerts = copy tempVerts
                        )
                        catch(seedVerts = #{})
                    )
                )
                3:
                (
                    if not savedFaces.isEmpty do
                    (
                        try
                        (
                            uv.setTVSubObjectMode 3
                            uv.selectFaces savedFaces
                            uv.faceToVertSelect()
                            tempVerts = copy (uv.getSelectedVertices())
                            seedVerts = copy tempVerts
                        )
                        catch(seedVerts = #{})
                    )
                )
                default:
                (
                    seedVerts = #{}
                )
            )

            try
            (
                uv.setTVSubObjectMode 1
                uv.selectVertices savedVerts
                uv.setTVSubObjectMode 2
                uv.selectEdges savedEdges
                uv.setTVSubObjectMode 3
                uv.selectFaces savedFaces
                if subMode >= 1 and subMode <= 3 do uv.setTVSubObjectMode subMode
            )
            catch()

            #(subMode, savedVerts, savedEdges, savedFaces, seedVerts)
        )

        fn restoreUVSelection selectionData =
        (
            if selectionData == undefined or selectionData.count < 5 then false
            else
            (
                local subMode = selectionData[1]
                local ok = true
                try
                (
                    uv.setTVSubObjectMode 1
                    uv.selectVertices selectionData[2]
                    uv.setTVSubObjectMode 2
                    uv.selectEdges selectionData[3]
                    uv.setTVSubObjectMode 3
                    uv.selectFaces selectionData[4]
                    if subMode >= 1 and subMode <= 3 do uv.setTVSubObjectMode subMode
                )
                catch(ok = false)
                ok
            )
        )

        /*
            Build ALL true UV shells from the active Unwrap topology.

            IMPORTANT:
            A packing shell is connected through SHARED UV EDGES, not merely
            through a shared TV vertex.  Vertex-only contact must NOT merge two
            shells, otherwise many visually separate pieces become one giant
            component and rotate together.

            Returned island format:
                #( islandVertexBitArray, boundaryEdgePairsArray )

            boundaryEdgePairsArray entries are #(tvVertA, tvVertB).
            Only boundary edges are kept because a minimum-area axis-aligned
            orientation is always represented by an outer-boundary direction;
            internal triangulation edges should not drive packing orientation.
        */

        fn uvEdgeRecordCompare a b =
        (
            if a[1] < b[1] then -1
            else if a[1] > b[1] then 1
            else if a[2] < b[2] then -1
            else if a[2] > b[2] then 1
            else if a[3] < b[3] then -1
            else if a[3] > b[3] then 1
            else 0
        )

        fn buildAllUVIslands =
        (
            local islands = #()
            local numVerts = 0
            local numFaces = 0
            try(numVerts = uv.NumberVertices())catch(numVerts = 0)
            try(numFaces = uv.numberPolygons())catch(numFaces = 0)

            if numVerts < 1 or numFaces < 1 then return islands

            local faceVerts = for f = 1 to numFaces collect #()
            local faceAdj = for f = 1 to numFaces collect #{}
            local boundaryByFace = for f = 1 to numFaces collect #()
            local edgeRecords = #()

            -- Read texture-face topology and make canonical UV edge records:
            -- #(minTV, maxTV, faceIndex).
            for f = 1 to numFaces do
            (
                local nPts = 0
                try(nPts = uv.numberPointsInFace f)catch(nPts = 0)

                if nPts > 1 do
                (
                    local fv = #()
                    for k = 1 to nPts do
                    (
                        local tv = 0
                        try(tv = uv.getVertexIndexFromFace f k)catch(tv = 0)
                        append fv tv
                    )
                    faceVerts[f] = fv

                    for k = 1 to fv.count do
                    (
                        local a = fv[k]
                        local b = fv[if k == fv.count then 1 else k + 1]
                        if a >= 1 and b >= 1 and a <= numVerts and b <= numVerts and a != b do
                        (
                            local lo = if a < b then a else b
                            local hi = if a < b then b else a
                            append edgeRecords #(lo, hi, f)
                        )
                    )
                )
            )

            if edgeRecords.count < 1 then return islands

            qsort edgeRecords uvEdgeRecordCompare

            -- Faces are adjacent ONLY when they share the same complete UV edge.
            -- An edge occurring once is a shell boundary candidate.
            local i = 1
            while i <= edgeRecords.count do
            (
                local lo = edgeRecords[i][1]
                local hi = edgeRecords[i][2]
                local firstFace = edgeRecords[i][3]
                local j = i + 1

                while j <= edgeRecords.count and edgeRecords[j][1] == lo and edgeRecords[j][2] == hi do
                    j += 1

                local groupCount = j - i
                if groupCount == 1 then
                (
                    append boundaryByFace[firstFace] #(lo, hi)
                )
                else
                (
                    -- Connect every face in this edge group to the first face.
                    -- This also behaves sensibly for rare non-manifold UV edges.
                    local r = i + 1
                    while r < j do
                    (
                        local otherFace = edgeRecords[r][3]
                        if otherFace != firstFace do
                        (
                            faceAdj[firstFace][otherFace] = true
                            faceAdj[otherFace][firstFace] = true
                        )
                        r += 1
                    )
                )

                i = j
            )

            -- Flood-fill FACE components.  This is the key difference from the
            -- previous version: touching at only one UV vertex does not connect.
            local visitedFaces = #{}

            for startFace = 1 to numFaces do
            (
                if faceVerts[startFace].count > 1 and not visitedFaces[startFace] do
                (
                    local queue = #(startFace)
                    local qIndex = 1
                    local componentFaces = #{}
                    local islandVerts = #{}
                    local boundaryPairs = #()
                    visitedFaces[startFace] = true

                    while qIndex <= queue.count do
                    (
                        local f = queue[qIndex]
                        qIndex += 1
                        componentFaces[f] = true

                        for tv in faceVerts[f] do
                        (
                            if tv >= 1 and tv <= numVerts do islandVerts[tv] = true
                        )

                        for pair in boundaryByFace[f] do append boundaryPairs pair

                        for n in faceAdj[f] do
                        (
                            if not visitedFaces[n] do
                            (
                                visitedFaces[n] = true
                                append queue n
                            )
                        )
                    )

                    if not islandVerts.isEmpty do append islands #(islandVerts, boundaryPairs, componentFaces)
                )
            )

            islands
        )

        fn filterTopologyIslandsBySelection allIslands selectionData =
        (
            /*
                If the active UV mode has a selection, return only complete UV
                shells touched by that selection.  A partial face/edge/vertex
                selection therefore promotes to its complete UV shell.

                If there is no active UV selection, return all shells so Auto can
                still be used globally.
            */
            if allIslands == undefined then return #()
            if selectionData == undefined or selectionData.count < 5 then return allIslands

            local seedVerts = selectionData[5]
            if seedVerts == undefined or seedVerts.isEmpty then return allIslands

            local filtered = #()
            for islandData in allIslands do
            (
                if islandData != undefined and islandData.count >= 1 do
                (
                    local islandVerts = islandData[1]
                    local hit = false
                    if islandVerts != undefined do
                    (
                        for v in seedVerts while not hit do
                        (
                            if islandVerts[v] do hit = true
                        )
                    )
                    if hit do append filtered islandData
                )
            )
            filtered
        )

        fn selectionScopeLabel selectionData =
        (
            if selectionData != undefined and selectionData.count >= 5 and selectionData[5] != undefined and not selectionData[5].isEmpty then
                "selected"
            else
                "all"
        )

        fn getPointsFromVerts vertBA =
        (
            local points = #()
            if vertBA != undefined do
            (
                for v in vertBA do
                (
                    local p = undefined
                    try(p = uv.getVertexPosition 0 v)catch(p = undefined)
                    if p != undefined do append points p
                )
            )
            points
        )

        fn centerFromVerts vertBA =
        (
            local pts = getPointsFromVerts vertBA
            if pts.count == 0 then undefined
            else
            (
                local c = [0.0,0.0,0.0]
                for p in pts do c += p
                c / pts.count
            )
        )

        fn bestCompactPair islandVerts edgePairs axisMode =
        (
            local islandPoints = getPointsFromVerts islandVerts
            if islandPoints.count < 2 or edgePairs.count < 1 then undefined
            else
            (
                local bestPair = undefined
                local bestCorrection = 0.0
                local bestArea = 1e30
                local bestMaxDim = 1e30
                local bestLength = -1.0
                local bestTurn = 1e30
                local testedAngles = #()

                for pair in edgePairs do
                (
                    if pair.count >= 2 do
                    (
                        local p1 = undefined
                        local p2 = undefined
                        try
                        (
                            p1 = uv.getVertexPosition 0 pair[1]
                            p2 = uv.getVertexPosition 0 pair[2]
                        )
                        catch
                        (
                            p1 = undefined
                            p2 = undefined
                        )

                        if p1 != undefined and p2 != undefined do
                        (
                            local dx = p2.x - p1.x
                            local dy = p2.y - p1.y
                            local edgeLen = sqrt((dx*dx) + (dy*dy))
                            if edgeLen > 0.0000001 do
                            (
                                local edgeAngle = atan2 dy dx
                                local baseCorrection = -(normalizeAxisAngle edgeAngle)
                                local correction = if axisMode == #horizontal then baseCorrection else (baseCorrection + 90.0)

                                local canonical = normalizeAxisAngle baseCorrection
                                local key = (floor((canonical / 0.25) + 0.5)) as integer

                                if (findItem testedAngles key) == 0 do
                                (
                                    append testedAngles key
                                    local score = compactBBoxScore islandPoints correction
                                    if score != undefined do
                                    (
                                        local area = score[1]
                                        local maxDim = score[2]
                                        local turn = abs(normalizeAxisAngle correction)
                                        local eps = 0.00000001
                                        local better = false

                                        if area < (bestArea - eps) then
                                            better = true
                                        else if abs(area - bestArea) <= eps then
                                        (
                                            if maxDim < (bestMaxDim - eps) then
                                                better = true
                                            else if abs(maxDim - bestMaxDim) <= eps then
                                            (
                                                if edgeLen > (bestLength + eps) then
                                                    better = true
                                                else if abs(edgeLen - bestLength) <= eps and turn < bestTurn do
                                                    better = true
                                            )
                                        )

                                        if better do
                                        (
                                            bestArea = area
                                            bestMaxDim = maxDim
                                            bestLength = edgeLen
                                            bestTurn = turn
                                            bestPair = pair
                                            bestCorrection = correction
                                        )
                                    )
                                )
                            )
                        )
                    )
                )

                if bestPair == undefined then undefined else #(bestPair, bestCorrection, bestArea)
            )
        )

        fn rotateIslandVerts islandVerts angleRad pivot =
        (
            if islandVerts == undefined or islandVerts.isEmpty or pivot == undefined then false
            else
            (
                local snapState = suspendAngleSnap()
                local ok = true
                try
                (
                    uv.selectVertices islandVerts
                    uv.RotateSelected angleRad [pivot.x,pivot.y,0]
                )
                catch(ok = false)
                restoreAngleSnap snapState
                ok
            )
        )

        fn alignTopologyIslandCompact islandData axisMode =
        (
            if islandData == undefined or islandData.count < 2 then false
            else
            (
                local islandVerts = islandData[1]
                local edgePairs = islandData[2]
                local best = bestCompactPair islandVerts edgePairs axisMode
                local pivot = centerFromVerts islandVerts

                if best == undefined or pivot == undefined then false
                else rotateIslandVerts islandVerts (degToRad best[2]) pivot
            )
        )

        fn bboxFromVerts vertBA =
        (
            if vertBA == undefined or vertBA.isEmpty then undefined
            else
            (
                local minX = 1e30
                local minY = 1e30
                local maxX = -1e30
                local maxY = -1e30
                local validCount = 0

                for v in vertBA do
                (
                    local p = undefined
                    try(p = uv.getVertexPosition 0 v)catch(p = undefined)
                    if p != undefined do
                    (
                        validCount += 1
                        if p.x < minX do minX = p.x
                        if p.x > maxX do maxX = p.x
                        if p.y < minY do minY = p.y
                        if p.y > maxY do maxY = p.y
                    )
                )

                if validCount < 1 then undefined
                else
                (
                    local w = maxX - minX
                    local h = maxY - minY
                    local cx = (minX + maxX) * 0.5
                    local cy = (minY + maxY) * 0.5
                    #(minX, minY, maxX, maxY, w, h, cx, cy)
                )
            )
        )

        fn buildArrangementItems topologyIslands =
        (
            local items = #()
            for islandData in topologyIslands do
            (
                if islandData != undefined and islandData.count >= 1 do
                (
                    local bb = bboxFromVerts islandData[1]
                    if bb != undefined do append items #(islandData, bb)
                )
            )
            items
        )


        fn arrangementGroupCenter items =
        (
            if items == undefined or items.count < 1 then undefined
            else
            (
                local minX = 1e30
                local minY = 1e30
                local maxX = -1e30
                local maxY = -1e30

                for item in items do
                (
                    local bb = item[2]
                    if bb[1] < minX do minX = bb[1]
                    if bb[2] < minY do minY = bb[2]
                    if bb[3] > maxX do maxX = bb[3]
                    if bb[4] > maxY do maxY = bb[4]
                )

                #((minX + maxX) * 0.5, (minY + maxY) * 0.5)
            )
        )

        fn topologyFaceSelection topologyIslands =
        (
            local faceSel = #{}
            if topologyIslands != undefined do
            (
                for islandData in topologyIslands do
                (
                    if islandData != undefined and islandData.count >= 3 do
                    (
                        for f in islandData[3] do faceSel[f] = true
                    )
                )
            )
            faceSel
        )

        fn activeUnwrapNode =
        (
            if selection.count == 1 then selection[1]
            else if capturedNode != undefined and isValidNode capturedNode then capturedNode
            else undefined
        )

        fn rescaleTopologyIslands topologyIslands =
        (
            local node = activeUnwrapNode()
            local faceSel = topologyFaceSelection topologyIslands
            if node == undefined or faceSel.isEmpty then false
            else
            (
                local ok = true
                try(uv.RescaleCluster faceSel node)catch(ok = false)
                ok
            )
        )

        fn rotateTopologyIslandsForArrange topologyIslands axisMode =
        (
            local rotated = 0
            if topologyIslands != undefined do
            (
                for islandData in topologyIslands do
                (
                    if alignTopologyIslandCompact islandData axisMode do rotated += 1
                )
            )
            rotated
        )

        fn rescaleCurrentIslands =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false

                if ensureUnwrapReady() then
                (
                    local selectionData = getCurrentSelectionAsVertices()
                    local allTopologyIslands = buildAllUVIslands()
                    local topologyIslands = filterTopologyIslandsBySelection allTopologyIslands selectionData
                    local totalCount = topologyIslands.count

                    if totalCount < 1 then
                    (
                        if selectionData != undefined do restoreUVSelection selectionData
                        setStatus "Rescale: no UV shells detected."
                    )
                    else
                    (
                        local oldElementMode = undefined
                        local oldLock = undefined
                        local ok = false
                        try(oldElementMode = uv.getTVElementMode())catch(oldElementMode = undefined)
                        try(oldLock = uv.getLock())catch(oldLock = undefined)

                        undo "Rescale UV Elements" on
                        (
                            try(uv.setTVElementMode false)catch()
                            try(uv.setLock false)catch()
                            ok = rescaleTopologyIslands topologyIslands
                            if oldLock != undefined do try(uv.setLock oldLock)catch()
                            if oldElementMode != undefined do try(uv.setTVElementMode oldElementMode)catch()
                            if selectionData != undefined do restoreUVSelection selectionData
                        )

                        try(uv.updateMap())catch()
                        try(uv.invalidateView())catch()
                        try(redrawViews())catch()

                        if ok then
                        (
                            local scopeLabel = selectionScopeLabel selectionData
                            setStatus ((totalCount as string) + " " + scopeLabel + " shells rescaled.")
                            result = true
                        )
                        else
                        (
                            messageBox "Rescale could not be applied. Select one object with an active Unwrap UVW modifier and try again." title:"Unfold UV"
                            setStatus "Rescale failed."
                        )
                    )
                )

                isBusy = false
                result
            )
        )

        fn sortArrangementItems items axisMode =
        (
            -- Stable insertion sort avoids MAXScript closure/comparator issues.
            local sorted = #()
            for item in items do
            (
                local key = if axisMode == #horizontal then item[2][7] else item[2][8]
                local inserted = false

                if sorted.count == 0 then
                (
                    append sorted item
                    inserted = true
                )
                else
                (
                    for i = 1 to sorted.count while not inserted do
                    (
                        local otherKey = if axisMode == #horizontal then sorted[i][2][7] else sorted[i][2][8]
                        local goesBefore = if axisMode == #horizontal then (key < otherKey) else (key > otherKey)
                        if goesBefore do
                        (
                            insertItem item sorted i
                            inserted = true
                        )
                    )
                )

                if not inserted do append sorted item
            )
            sorted
        )

        fn moveIslandVerts islandVerts offset =
        (
            if islandVerts == undefined or islandVerts.isEmpty then false
            else
            (
                local ok = true
                try
                (
                    uv.selectVertices islandVerts
                    uv.moveSelected [offset.x, offset.y, 0]
                )
                catch(ok = false)
                ok
            )
        )

        fn alignShellBounds edgeMode =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false

                if ensureUnwrapReady() then
                (
                    local selectionData = getCurrentSelectionAsVertices()
                    local allTopologyIslands = buildAllUVIslands()
                    local topologyIslands = filterTopologyIslandsBySelection allTopologyIslands selectionData
                    local items = buildArrangementItems topologyIslands
                    local totalCount = items.count

                    if totalCount < 1 then
                    (
                        if selectionData != undefined do restoreUVSelection selectionData
                        messageBox "No valid UV shells could be detected in the active Unwrap." title:"Unfold UV"
                        setStatus "Align: no UV shells detected."
                    )
                    else
                    (
                        local targetValue = undefined
                        case edgeMode of
                        (
                            #bottom: for item in items do if targetValue == undefined or item[2][2] < targetValue do targetValue = item[2][2]
                            #top:    for item in items do if targetValue == undefined or item[2][4] > targetValue do targetValue = item[2][4]
                            #left:   for item in items do if targetValue == undefined or item[2][1] < targetValue do targetValue = item[2][1]
                            #right:  for item in items do if targetValue == undefined or item[2][3] > targetValue do targetValue = item[2][3]
                        )

                        local successCount = 0
                        local oldElementMode = undefined
                        local oldLock = undefined
                        try(oldElementMode = uv.getTVElementMode())catch(oldElementMode = undefined)
                        try(oldLock = uv.getLock())catch(oldLock = undefined)

                        undo "Align UV Shell Bounds" on
                        (
                            try(uv.setTVElementMode false)catch()
                            try(uv.setLock false)catch()
                            try(uv.setTVSubObjectMode 1)catch()

                            for item in items do
                            (
                                local islandData = item[1]
                                local bb = item[2]
                                local offset = [0.0, 0.0, 0.0]

                                case edgeMode of
                                (
                                    #bottom: offset.y = targetValue - bb[2]
                                    #top:    offset.y = targetValue - bb[4]
                                    #left:   offset.x = targetValue - bb[1]
                                    #right:  offset.x = targetValue - bb[3]
                                )

                                if (abs offset.x) <= 0.00000001 and (abs offset.y) <= 0.00000001 then
                                    successCount += 1
                                else if moveIslandVerts islandData[1] offset do
                                    successCount += 1
                            )

                            if oldLock != undefined do try(uv.setLock oldLock)catch()
                            if oldElementMode != undefined do try(uv.setTVElementMode oldElementMode)catch()
                            if selectionData != undefined do restoreUVSelection selectionData
                        )

                        try(uv.updateMap())catch()
                        try(uv.invalidateView())catch()
                        try(redrawViews())catch()

                        local alignLabel = case edgeMode of
                        (
                            #bottom: "Bottom"
                            #top: "Top"
                            #left: "Left"
                            #right: "Right"
                            default: "Bounds"
                        )
                        local scopeLabel = selectionScopeLabel selectionData
                        setStatus ((successCount as string) + "/" + (totalCount as string) + " " + scopeLabel + " shells -> " + alignLabel + " Align.")
                        result = (successCount > 0)
                    )
                )

                isBusy = false
                result
            )
        )

        fn arrangeAllUVIslands axisMode =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false

                if ensureUnwrapReady() then
                (
                    local selectionData = getCurrentSelectionAsVertices()
                    local allTopologyIslands = buildAllUVIslands()
                    local topologyIslands = filterTopologyIslandsBySelection allTopologyIslands selectionData
                    local initialItems = buildArrangementItems topologyIslands
                    local totalCount = initialItems.count

                    if totalCount < 1 then
                    (
                        if selectionData != undefined do restoreUVSelection selectionData
                        messageBox "No valid UV shells could be detected in the active Unwrap." title:"Unfold UV"
                        setStatus "Arrange: no UV shells detected."
                    )
                    else
                    (
                        local originalCenter = arrangementGroupCenter initialItems
                        local gap = spn_spacing.value
                        local successCount = 0
                        local rescaleOK = true
                        local oldElementMode = undefined
                        local oldLock = undefined
                        try(oldElementMode = uv.getTVElementMode())catch(oldElementMode = undefined)
                        try(oldLock = uv.getLock())catch(oldLock = undefined)

                        undo "Arrange UV Islands" on
                        (
                            try(uv.setTVElementMode false)catch()
                            try(uv.setLock false)catch()
                            try(uv.setTVSubObjectMode 1)catch()

                            if cb_arrRescale.checked do rescaleOK = rescaleTopologyIslands topologyIslands
                            if cb_arrRotate.checked do rotateTopologyIslandsForArrange topologyIslands axisMode

                            local items = buildArrangementItems topologyIslands
                            local sortedItems = sortArrangementItems items axisMode
                            local totalSpan = 0.0
                            local groupCenterX = if originalCenter == undefined then 0.0 else originalCenter[1]
                            local groupCenterY = if originalCenter == undefined then 0.0 else originalCenter[2]

                            if axisMode == #horizontal then
                            (
                                for item in sortedItems do totalSpan += item[2][5]
                            )
                            else
                            (
                                for item in sortedItems do totalSpan += item[2][6]
                            )
                            if sortedItems.count > 1 do totalSpan += gap * (sortedItems.count - 1)

                            local cursor = if axisMode == #horizontal then (groupCenterX - totalSpan * 0.5) else (groupCenterY + totalSpan * 0.5)

                            for item in sortedItems do
                            (
                                local islandData = item[1]
                                local bb = item[2]
                                local targetX = bb[7]
                                local targetY = bb[8]

                                if axisMode == #horizontal then
                                (
                                    targetX = cursor + (bb[5] * 0.5)
                                    targetY = groupCenterY
                                    cursor += bb[5] + gap
                                )
                                else
                                (
                                    targetX = groupCenterX
                                    targetY = cursor - (bb[6] * 0.5)
                                    cursor -= bb[6] + gap
                                )

                                if moveIslandVerts islandData[1] [targetX - bb[7], targetY - bb[8], 0] do successCount += 1
                            )

                            if oldLock != undefined do try(uv.setLock oldLock)catch()
                            if oldElementMode != undefined do try(uv.setTVElementMode oldElementMode)catch()
                            if selectionData != undefined do restoreUVSelection selectionData
                        )

                        try(uv.updateMap())catch()
                        try(uv.invalidateView())catch()
                        try(redrawViews())catch()

                        local axisLabel = if axisMode == #horizontal then "H-Row" else "V-Column"
                        local scopeLabel = selectionScopeLabel selectionData
                        local optionText = " | Rotate " + (if cb_arrRotate.checked then "On" else "Off") + " | Rescale " + (if cb_arrRescale.checked then "On" else "Off")
                        if cb_arrRescale.checked and not rescaleOK do optionText += "(failed)"
                        setStatus ((successCount as string) + "/" + (totalCount as string) + " " + scopeLabel + " shells | " + axisLabel + " | Pad " + (formattedPrint gap format:".4f") + optionText)
                        result = (successCount > 0)
                    )
                )

                isBusy = false
                result
            )
        )


        fn compactItemArea item =
        (
            if item == undefined or item.count < 2 then 0.0
            else
            (
                local bb = item[2]
                bb[5] * bb[6]
            )
        )

        fn compactItemThinness item =
        (
            if item == undefined or item.count < 2 then 0.0
            else
            (
                local bb = item[2]
                local smallDim = if bb[5] < bb[6] then bb[5] else bb[6]
                local largeDim = if bb[5] > bb[6] then bb[5] else bb[6]
                if smallDim <= 0.0000001 then 999999.0 else (largeDim / smallDim)
            )
        )

        fn sortCompactItems items =
        (
            -- Large/normal shells first. Very thin strips deliberately go last,
            -- even when their bounding-box area is relatively large.
            local sorted = #()
            local thinThreshold = 5.0

            for item in items do
            (
                local itemArea = compactItemArea item
                local itemThin = compactItemThinness item
                local itemClass = if itemThin >= thinThreshold then 1 else 0
                local inserted = false

                for i = 1 to sorted.count while not inserted do
                (
                    local other = sorted[i]
                    local otherArea = compactItemArea other
                    local otherThin = compactItemThinness other
                    local otherClass = if otherThin >= thinThreshold then 1 else 0

                    local before = false
                    if itemClass < otherClass then
                        before = true
                    else if itemClass == otherClass and itemArea > otherArea then
                        before = true
                    else if itemClass == otherClass and abs(itemArea - otherArea) <= 0.00000001 then
                    (
                        -- For equal area, keep the less extreme aspect first.
                        if itemThin < otherThin do before = true
                    )

                    if before do
                    (
                        insertItem item sorted i
                        inserted = true
                    )
                )

                if not inserted do append sorted item
            )
            sorted
        )

        fn packHorizontalShelves sortedItems targetWidth gap =
        (
            local rows = #()
            local rowItems = #()
            local rowWidth = 0.0
            local rowHeight = 0.0

            for item in sortedItems do
            (
                local bb = item[2]
                local w = bb[5]
                local h = bb[6]
                local nextWidth = if rowItems.count == 0 then w else (rowWidth + gap + w)

                if rowItems.count > 0 and nextWidth > targetWidth then
                (
                    append rows #(rowItems, rowWidth, rowHeight)
                    rowItems = #()
                    rowWidth = 0.0
                    rowHeight = 0.0
                )

                append rowItems item
                if rowItems.count == 1 then rowWidth = w else rowWidth += gap + w
                if h > rowHeight do rowHeight = h
            )

            if rowItems.count > 0 do append rows #(rowItems, rowWidth, rowHeight)
            if rows.count == 0 then return undefined

            local blockWidth = 0.0
            local blockHeight = 0.0
            for row in rows do
            (
                if row[2] > blockWidth do blockWidth = row[2]
                blockHeight += row[3]
            )
            if rows.count > 1 do blockHeight += gap * (rows.count - 1)

            local placements = #()
            local yCursor = blockHeight * 0.5

            for row in rows do
            (
                local rowItemsLocal = row[1]
                local rowWidthLocal = row[2]
                local rowHeightLocal = row[3]
                local xCursor = -(rowWidthLocal * 0.5)
                local rowCenterY = yCursor - (rowHeightLocal * 0.5)

                for item in rowItemsLocal do
                (
                    local bb = item[2]
                    local cx = xCursor + (bb[5] * 0.5)
                    append placements #(item, cx, rowCenterY)
                    xCursor += bb[5] + gap
                )

                yCursor -= rowHeightLocal + gap
            )

            #(placements, blockWidth, blockHeight)
        )

        fn packVerticalShelves sortedItems targetHeight gap =
        (
            local cols = #()
            local colItems = #()
            local colWidth = 0.0
            local colHeight = 0.0

            for item in sortedItems do
            (
                local bb = item[2]
                local w = bb[5]
                local h = bb[6]
                local nextHeight = if colItems.count == 0 then h else (colHeight + gap + h)

                if colItems.count > 0 and nextHeight > targetHeight then
                (
                    append cols #(colItems, colWidth, colHeight)
                    colItems = #()
                    colWidth = 0.0
                    colHeight = 0.0
                )

                append colItems item
                if colItems.count == 1 then colHeight = h else colHeight += gap + h
                if w > colWidth do colWidth = w
            )

            if colItems.count > 0 do append cols #(colItems, colWidth, colHeight)
            if cols.count == 0 then return undefined

            local blockWidth = 0.0
            local blockHeight = 0.0
            for col in cols do
            (
                blockWidth += col[2]
                if col[3] > blockHeight do blockHeight = col[3]
            )
            if cols.count > 1 do blockWidth += gap * (cols.count - 1)

            local placements = #()
            local xCursor = -(blockWidth * 0.5)

            for col in cols do
            (
                local colItemsLocal = col[1]
                local colWidthLocal = col[2]
                local colHeightLocal = col[3]
                local colCenterX = xCursor + (colWidthLocal * 0.5)
                local yCursor = colHeightLocal * 0.5

                for item in colItemsLocal do
                (
                    local bb = item[2]
                    local cy = yCursor - (bb[6] * 0.5)
                    append placements #(item, colCenterX, cy)
                    yCursor -= bb[6] + gap
                )

                xCursor += colWidthLocal + gap
            )

            #(placements, blockWidth, blockHeight)
        )

        fn compactPackScore packData desiredRatio =
        (
            if packData == undefined or packData.count < 3 then 1e30
            else
            (
                local w = packData[2]
                local h = packData[3]
                if w <= 0.0000001 or h <= 0.0000001 then 1e30
                else
                (
                    local area = w * h
                    local ratio = w / h
                    local penalty = abs(ratio - desiredRatio) / desiredRatio
                    area * (1.0 + (penalty * 0.20))
                )
            )
        )

        fn findBestCompactPack sortedItems orientation gap =
        (
            if sortedItems.count == 0 then return undefined

            local totalArea = 0.0
            local maxW = 0.0
            local maxH = 0.0
            for item in sortedItems do
            (
                local bb = item[2]
                totalArea += bb[5] * bb[6]
                if bb[5] > maxW do maxW = bb[5]
                if bb[6] > maxH do maxH = bb[6]
            )

            if totalArea <= 0.0000001 then return undefined

            local desiredRatio = if orientation == #horizontal then 1.65 else (1.0 / 1.65)
            local bestPack = undefined
            local bestScore = 1e30
            local factors = #(0.72, 0.84, 0.94, 1.0, 1.08, 1.20, 1.36, 1.55)

            if orientation == #horizontal then
            (
                local baseWidth = sqrt(totalArea * desiredRatio)
                for f in factors do
                (
                    local targetWidth = if maxW > (baseWidth * f) then maxW else (baseWidth * f)
                    local candidate = packHorizontalShelves sortedItems targetWidth gap
                    local score = compactPackScore candidate desiredRatio
                    if score < bestScore do
                    (
                        bestScore = score
                        bestPack = candidate
                    )
                )
            )
            else
            (
                local baseHeight = sqrt(totalArea / desiredRatio)
                for f in factors do
                (
                    local targetHeight = if maxH > (baseHeight * f) then maxH else (baseHeight * f)
                    local candidate = packVerticalShelves sortedItems targetHeight gap
                    local score = compactPackScore candidate desiredRatio
                    if score < bestScore do
                    (
                        bestScore = score
                        bestPack = candidate
                    )
                )
            )

            bestPack
        )

        fn coordAlreadyExists coords value =
        (
            local found = false
            for c in coords while not found do
            (
                if abs(c - value) <= 0.0000001 do found = true
            )
            found
        )

        fn placementOverlaps x y w h placed gap =
        (
            local hit = false
            for p in placed while not hit do
            (
                local px = p[2]
                local py = p[3]
                local pw = p[4]
                local ph = p[5]
                local separated = ((x + w + gap) <= px) or ((px + pw + gap) <= x) or ((y + h + gap) <= py) or ((py + ph + gap) <= y)
                if not separated do hit = true
            )
            hit
        )

        fn gapFillCandidateScore width height desiredRatio =
        (
            if width <= 0.0000001 or height <= 0.0000001 then 1e30
            else
            (
                local area = width * height
                local ratio = width / height
                local ratioPenalty = abs(ratio - desiredRatio) / desiredRatio
                area * (1.0 + ratioPenalty * 0.30)
            )
        )

        fn findGapFillPack sortedItems orientation gap =
        (
            if sortedItems == undefined or sortedItems.count < 1 then return undefined

            -- For very large shell counts, use the fast shelf solver rather than
            -- an expensive candidate-grid search.
            if sortedItems.count > 140 then return findBestCompactPack sortedItems orientation gap

            local desiredRatio = if orientation == #horizontal then 1.70 else (1.0 / 1.70)
            local placed = #()
            local currentW = 0.0
            local currentH = 0.0

            for itemIndex = 1 to sortedItems.count do
            (
                local item = sortedItems[itemIndex]
                local bb = item[2]
                local w = bb[5]
                local h = bb[6]

                if itemIndex == 1 then
                (
                    append placed #(item, 0.0, 0.0, w, h)
                    currentW = w
                    currentH = h
                )
                else
                (
                    local xs = #(0.0)
                    local ys = #(0.0)
                    for p in placed do
                    (
                        local newX = p[2] + p[4] + gap
                        local newY = p[3] + p[5] + gap
                        if not coordAlreadyExists xs newX do append xs newX
                        if not coordAlreadyExists ys newY do append ys newY
                    )

                    local bestX = undefined
                    local bestY = undefined
                    local bestW = 0.0
                    local bestH = 0.0
                    local bestScore = 1e30
                    local bestArea = 1e30

                    for x in xs do
                    (
                        for y in ys do
                        (
                            if not placementOverlaps x y w h placed gap do
                            (
                                local candidateW = if (x + w) > currentW then (x + w) else currentW
                                local candidateH = if (y + h) > currentH then (y + h) else currentH
                                local score = gapFillCandidateScore candidateW candidateH desiredRatio
                                local area = candidateW * candidateH

                                if score < (bestScore - 0.00000001) or (abs(score - bestScore) <= 0.00000001 and area < bestArea) do
                                (
                                    bestScore = score
                                    bestArea = area
                                    bestX = x
                                    bestY = y
                                    bestW = candidateW
                                    bestH = candidateH
                                )
                            )
                        )
                    )

                    -- Safety fallback: append to the primary growth direction.
                    if bestX == undefined then
                    (
                        if orientation == #horizontal then
                        (
                            bestX = currentW + gap
                            bestY = 0.0
                        )
                        else
                        (
                            bestX = 0.0
                            bestY = currentH + gap
                        )
                        bestW = if (bestX + w) > currentW then (bestX + w) else currentW
                        bestH = if (bestY + h) > currentH then (bestY + h) else currentH
                    )

                    append placed #(item, bestX, bestY, w, h)
                    currentW = bestW
                    currentH = bestH
                )
            )

            local placements = #()
            for p in placed do
            (
                local cx = p[2] + (p[4] * 0.5) - (currentW * 0.5)
                local cy = p[3] + (p[5] * 0.5) - (currentH * 0.5)
                append placements #(p[1], cx, cy)
            )

            #(placements, currentW, currentH)
        )

        fn arrangeCompactBlock orientation =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false

                if ensureUnwrapReady() then
                (
                    local selectionData = getCurrentSelectionAsVertices()
                    local allTopologyIslands = buildAllUVIslands()
                    local topologyIslands = filterTopologyIslandsBySelection allTopologyIslands selectionData
                    local initialItems = buildArrangementItems topologyIslands
                    local totalCount = initialItems.count

                    if totalCount < 1 then
                    (
                        if selectionData != undefined do restoreUVSelection selectionData
                        messageBox "No valid UV shells could be detected in the active Unwrap." title:"Unfold UV"
                        setStatus "Compact Block: no UV shells detected."
                    )
                    else
                    (
                        local originalCenter = arrangementGroupCenter initialItems
                        local gap = spn_spacing.value
                        local successCount = 0
                        local rescaleOK = true
                        local packData = undefined
                        local oldElementMode = undefined
                        local oldLock = undefined
                        try(oldElementMode = uv.getTVElementMode())catch(oldElementMode = undefined)
                        try(oldLock = uv.getLock())catch(oldLock = undefined)

                        undo "Compact Arrange UV Islands" on
                        (
                            try(uv.setTVElementMode false)catch()
                            try(uv.setLock false)catch()
                            try(uv.setTVSubObjectMode 1)catch()

                            if cb_arrRescale.checked do rescaleOK = rescaleTopologyIslands topologyIslands
                            if cb_arrRotate.checked do rotateTopologyIslandsForArrange topologyIslands orientation

                            local items = buildArrangementItems topologyIslands
                            local sortedItems = sortCompactItems items
                            packData = if cb_fillGaps.checked then (findGapFillPack sortedItems orientation gap) else (findBestCompactPack sortedItems orientation gap)

                            if packData != undefined do
                            (
                                local groupCenterX = if originalCenter == undefined then 0.0 else originalCenter[1]
                                local groupCenterY = if originalCenter == undefined then 0.0 else originalCenter[2]
                                local placements = packData[1]

                                for placement in placements do
                                (
                                    local item = placement[1]
                                    local islandData = item[1]
                                    local bb = item[2]
                                    local targetX = groupCenterX + placement[2]
                                    local targetY = groupCenterY + placement[3]
                                    if moveIslandVerts islandData[1] [targetX - bb[7], targetY - bb[8], 0] do successCount += 1
                                )
                            )

                            if oldLock != undefined do try(uv.setLock oldLock)catch()
                            if oldElementMode != undefined do try(uv.setTVElementMode oldElementMode)catch()
                            if selectionData != undefined do restoreUVSelection selectionData
                        )

                        try(uv.updateMap())catch()
                        try(uv.invalidateView())catch()
                        try(redrawViews())catch()

                        if packData == undefined then
                        (
                            setStatus "Compact Block: could not build a layout."
                        )
                        else
                        (
                            local modeLabel = if orientation == #horizontal then "Compact Block-H" else "Compact Block V"
                            local scopeLabel = selectionScopeLabel selectionData
                            local blockW = packData[2]
                            local blockH = packData[3]
                            local fillLabel = if cb_fillGaps.checked then "Fill Gaps" else "Shelves"
                            local optionText = " | " + fillLabel + " | Rotate " + (if cb_arrRotate.checked then "On" else "Off") + " | Rescale " + (if cb_arrRescale.checked then "On" else "Off")
                            if cb_arrRescale.checked and not rescaleOK do optionText += "(failed)"
                            setStatus ((successCount as string) + "/" + (totalCount as string) + " " + scopeLabel + " shells | " + modeLabel + " | " + (formattedPrint blockW format:".3f") + " x " + (formattedPrint blockH format:".3f") + optionText)
                            result = successCount > 0
                        )
                    )
                )

                isBusy = false
                result
            )
        )


        ----------------------------------------------------------------------
        -- NATIVE PACK TOGETHER
        -- Mirrors 3ds Max Arrange Elements > Pack Together behavior:
        --   * selected shells only when there is an active UV selection
        --   * all shells when nothing is selected
        --   * no normalization of the whole result
        --   * honors this tool's Rotate / Rescale / Space controls
        --
        -- Compact Block H remains the custom landscape-biased packer.
        ----------------------------------------------------------------------
        fn nativePackTogether =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false

                if ensureUnwrapReady() then
                (
                    local selectionData = getCurrentSelectionAsVertices()
                    local allTopologyIslands = buildAllUVIslands()
                    local topologyIslands = filterTopologyIslandsBySelection allTopologyIslands selectionData
                    local faceSel = topologyFaceSelection topologyIslands
                    local totalCount = topologyIslands.count

                    if totalCount < 1 then
                    (
                        if selectionData != undefined do restoreUVSelection selectionData
                        setStatus "Pack Together: no UV shells detected."
                    )
                    else
                    (
                        local oldPackRescale = undefined
                        local hadExplicitSelection = false
                        if selectionData != undefined and selectionData.count >= 5 and selectionData[5] != undefined do
                            hadExplicitSelection = not selectionData[5].isEmpty

                        try(oldPackRescale = uv.GetPackRescaleCluster())catch(oldPackRescale = undefined)

                        undo "Native Pack Together" on
                        (
                            try
                            (
                                -- Pack Together acts on selected clusters when a
                                -- selection exists, otherwise on every cluster.
                                -- Polygon mode gives Max an unambiguous cluster scope.
                                uv.setTVSubObjectMode 3
                                if hadExplicitSelection then
                                    uv.selectFaces faceSel
                                else
                                    uv.selectFaces #{}

                                -- Match the Arrange Elements switches.
                                try(uv.SetPackRescaleCluster cb_arrRescale.checked)catch()

                                -- method 3 = Unfold3D packer in modern 3ds Max.
                                -- normalize:false is the defining Pack Together behavior.
                                -- fillholes:true lets the native packer use available gaps;
                                -- this is internal to packing and does not alter shell topology.
                                uv.pack 3 spn_spacing.value false cb_arrRotate.checked true

                                result = true
                            )
                            catch
                            (
                                result = false
                            )

                            if oldPackRescale != undefined do try(uv.SetPackRescaleCluster oldPackRescale)catch()
                            if selectionData != undefined do restoreUVSelection selectionData
                        )

                        try(uv.updateMap())catch()
                        try(uv.invalidateView())catch()
                        try(redrawViews())catch()

                        if result then
                        (
                            local scopeLabel = selectionScopeLabel selectionData
                            setStatus ((totalCount as string) + " " + scopeLabel + " shells | Native Pack Together | Rotate " +
                                       (if cb_arrRotate.checked then "On" else "Off") + " | Rescale " +
                                       (if cb_arrRescale.checked then "On" else "Off") + " | Space " +
                                       (formattedPrint spn_spacing.value format:".4f"))
                        )
                        else
                        (
                            setStatus "Pack Together failed."
                            messageBox "3ds Max native Pack Together could not complete on the current UV selection." title:"Unfold UV - Pack Together"
                        )
                    )
                )

                isBusy = false
                result
            )
        )


        -- Auto/captured topology rotations always use the island center.
        fn topologyPivot islandData =
        (
            if islandData == undefined or islandData.count < 1 then undefined
            else centerFromVerts islandData[1]
        )

        fn captureIslands =
        (
            if isBusy then false
            else
            (
                isBusy = true
                clearCapture updateButton:false
                uv = resolveUnwrap()

                local result = false
                if ensureUnwrapReady() then
                (
                    capturedNode = if selection.count == 1 then selection[1] else undefined
                    capturedMode = rb_workMode.state

                    if capturedMode == 1 then
                    (
                        -- AUTO CAPTURE uses the active UV component selection as
                        -- a shell filter.  Partial face/edge/vertex selections are
                        -- promoted to their complete UV shells.  With no active
                        -- UV selection it deliberately falls back to all shells.
                        local selectionData = getCurrentSelectionAsVertices()
                        local allTopologyIslands = buildAllUVIslands()
                        capturedTopologyIslands = filterTopologyIslandsBySelection allTopologyIslands selectionData
                        local scopeLabel = selectionScopeLabel selectionData
                        setStatus ("Scanning " + scopeLabel + " UV shells...")
                        capturedSelectionData = selectionData
                        restoreUVSelection selectionData

                        if capturedTopologyIslands.count > 0 then
                        (
                            chk_capture.state = true
                            chk_capture.text = "Captured"
                            local scopeLabel2 = selectionScopeLabel selectionData
                            setStatus ((capturedTopologyIslands.count as string) + " " + scopeLabel2 + " UV shells captured - ready.")
                            result = true
                        )
                        else
                        (
                            clearCapture updateButton:false
                            chk_capture.state = false
                            messageBox "No valid UV shells could be detected in the active Unwrap." title:"Unfold UV"
                            setStatus "Nothing captured."
                        )
                    )
                    else
                    (
                        -- MANUAL CAPTURE remains one selected reference edge per shell.
                        local subMode = 0
                        try(subMode = uv.getTVSubObjectMode())catch(subMode = 0)
                        if subMode != 2 then
                        (
                            chk_capture.state = false
                            messageBox "Manual mode requires EDGE sub-object mode. Select one reference edge per island, then Capture Islands." title:"Unfold UV"
                            setStatus "Manual capture: Edge mode required."
                        )
                        else if buildReferenceEdges capturedMode then
                        (
                            chk_capture.state = true
                            chk_capture.text = "Captured"
                            setStatus ((referenceEdges.count as string) + " manual islands captured - ready.")
                            result = true
                        )
                        else
                        (
                            clearCapture updateButton:false
                            chk_capture.state = false
                            messageBox "No valid UV edge selection was found." title:"Unfold UV"
                            setStatus "Nothing captured."
                        )
                    )
                )
                else
                (
                    chk_capture.state = false
                )

                isBusy = false
                result
            )
        )

        fn restoreCapturedSelection =
        (
            if uv != undefined do
            (
                if capturedMode == 1 and capturedSelectionData != undefined then
                    restoreUVSelection capturedSelectionData
                else if capturedEdges != undefined do
                    try(uv.selectEdges capturedEdges)catch()
            )
        )

        fn rotateCaptured angleDeg =
        (
            if captureStillValid() then
            (
                local successCount = 0

                if capturedMode == 1 then
                (
                    local oldElementMode = undefined
                    local oldLock = undefined
                    try(oldElementMode = uv.getTVElementMode())catch(oldElementMode = undefined)
                    try(oldLock = uv.getLock())catch(oldLock = undefined)

                    undo "Unfold UV" on
                    (
                        try(uv.setTVElementMode false)catch()
                        try(uv.setLock false)catch()
                        try(uv.setTVSubObjectMode 1)catch()

                        for islandData in capturedTopologyIslands do
                        (
                            local pivot = topologyPivot islandData
                            if rotateIslandVerts islandData[1] (degToRad angleDeg) pivot do successCount += 1
                        )

                        if oldLock != undefined do try(uv.setLock oldLock)catch()
                        if oldElementMode != undefined do try(uv.setTVElementMode oldElementMode)catch()
                        restoreCapturedSelection()
                    )
                    setStatus ((successCount as string) + "/" + (capturedTopologyIslands.count as string) + " islands rotated " + (formattedPrint angleDeg format:".1f") + " deg.")
                )
                else
                (
                    undo "Unfold UV" on
                    (
                        for refEdge in referenceEdges do
                        (
                            if rotateIsland refEdge (degToRad angleDeg) do successCount += 1
                        )
                        restoreCapturedSelection()
                    )
                    setStatus ((successCount as string) + "/" + (referenceEdges.count as string) + " islands rotated " + (formattedPrint angleDeg format:".1f") + " deg.")
                )
            )
        )

        -- Pro rotation action:
        -- 1) If Capture Islands is active, rotate the captured shells.
        -- 2) Otherwise rotate the LIVE UV selection.
        -- 3) Auto mode with no active UV selection deliberately rotates all shells,
        --    matching the tool's existing selection-scope rule.
        fn rotateCurrentSelection angleDeg =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false

                if ensureUnwrapReady() then
                (
                    local subMode = 0
                    try(subMode = uv.getTVSubObjectMode())catch(subMode = 0)

                    if rb_workMode.state == 1 then
                    (
                        local selectionData = getCurrentSelectionAsVertices()
                        local allTopologyIslands = buildAllUVIslands()
                        local topologyIslands = filterTopologyIslandsBySelection allTopologyIslands selectionData
                        local scopeLabel = selectionScopeLabel selectionData
                        local totalCount = topologyIslands.count
                        local successCount = 0
                        local oldElementMode = undefined
                        local oldLock = undefined

                        try(oldElementMode = uv.getTVElementMode())catch(oldElementMode = undefined)
                        try(oldLock = uv.getLock())catch(oldLock = undefined)

                        if totalCount < 1 then
                        (
                            if selectionData != undefined do restoreUVSelection selectionData
                            messageBox "No UV shells could be detected in the active Unwrap." title:"Unfold UV"
                            setStatus "Rotate: no UV shells detected."
                        )
                        else
                        (
                            undo "Unfold UV" on
                            (
                                try(uv.setTVElementMode false)catch()
                                try(uv.setLock false)catch()
                                try(uv.setTVSubObjectMode 1)catch()

                                for islandData in topologyIslands do
                                (
                                    local pivot = topologyPivot islandData
                                    if rotateIslandVerts islandData[1] (degToRad angleDeg) pivot do successCount += 1
                                )

                                if oldLock != undefined do try(uv.setLock oldLock)catch()
                                if oldElementMode != undefined do try(uv.setTVElementMode oldElementMode)catch()
                                if selectionData != undefined do restoreUVSelection selectionData
                            )

                            setStatus ("Rotate: " + (successCount as string) + "/" + (totalCount as string) + " " + scopeLabel + " shells | " + (formattedPrint angleDeg format:".1f") + " deg.")
                            result = successCount > 0
                        )
                    )
                    else
                    (
                        -- Manual mode rotates each island around the center of its
                        -- currently selected reference edge.
                        if subMode != 2 then
                        (
                            messageBox "Manual mode uses selected UV edges. Switch the UV Editor to EDGE mode and select one reference edge per island." title:"Unfold UV"
                            setStatus "Manual rotate: Edge mode required."
                        )
                        else
                        (
                            local originalSelection = undefined
                            try(originalSelection = copy (uv.getSelectedEdges()))catch(originalSelection = undefined)

                            if originalSelection == undefined or originalSelection.isEmpty then
                            (
                                messageBox "Select one UV reference edge on each island you want to rotate." title:"Unfold UV"
                                setStatus "Manual rotate: no UV edge selection."
                            )
                            else
                            (
                                local directRefs = buildDirectReferenceEdges originalSelection
                                local totalCount = directRefs.count
                                local successCount = 0

                                undo "Unfold UV" on
                                (
                                    for refEdge in directRefs do
                                    (
                                        if rotateIsland refEdge (degToRad angleDeg) do successCount += 1
                                    )
                                    try(uv.selectEdges originalSelection)catch()
                                )

                                setStatus ("Manual rotate: " + (successCount as string) + "/" + (totalCount as string) + " islands | " + (formattedPrint angleDeg format:".1f") + " deg.")
                                result = successCount > 0
                            )
                        )
                    )
                )

                isBusy = false
                result
            )
        )

        fn rotatePro angleDeg =
        (
            -- Capture remains useful for repeated rotations, but it is no longer
            -- mandatory.  If the capture is stale, clear it and use the live
            -- selection instead of making the buttons appear dead.
            if chk_capture.state then
            (
                if captureStillValid() then
                (
                    rotateCaptured angleDeg
                )
                else
                (
                    clearCapture()
                    rotateCurrentSelection angleDeg
                )
            )
            else
            (
                rotateCurrentSelection angleDeg
            )
        )

        fn alignCurrentSelection axisMode =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false

                if ensureUnwrapReady() then
                (
                    local subMode = 0
                    try(subMode = uv.getTVSubObjectMode())catch(subMode = 0)

                    if rb_workMode.state == 1 then
                    (
                        -- AUTO uses the ACTIVE UV selection as a shell filter.
                        -- Any selected face/element/edge/vertex promotes to its full
                        -- UV shell.  Unselected shells remain untouched.  If there
                        -- is no active UV selection, Auto deliberately processes all
                        -- shells to preserve the global workflow.
                        local selectionData = getCurrentSelectionAsVertices()
                        local allTopologyIslands = buildAllUVIslands()
                        local topologyIslands = filterTopologyIslandsBySelection allTopologyIslands selectionData
                        local scopeLabel = selectionScopeLabel selectionData

                        setStatus ("Auto: scanning " + scopeLabel + " UV shells...")

                        local totalCount = topologyIslands.count
                        local successCount = 0
                        local oldElementMode = undefined
                        local oldLock = undefined

                        try(oldElementMode = uv.getTVElementMode())catch(oldElementMode = undefined)
                        try(oldLock = uv.getLock())catch(oldLock = undefined)

                        if totalCount < 1 then
                        (
                            if selectionData != undefined do restoreUVSelection selectionData
                            messageBox "No UV shells could be detected in the active Unwrap." title:"Unfold UV"
                            setStatus "Auto: no UV shells detected."
                        )
                        else
                        (
                            undo "Auto Orient UV" on
                            (
                                try(uv.setTVElementMode false)catch()
                                try(uv.setLock false)catch()
                                try(uv.setTVSubObjectMode 1)catch()

                                for islandData in topologyIslands do
                                (
                                    if alignTopologyIslandCompact islandData axisMode do successCount += 1
                                )

                                if oldLock != undefined do try(uv.setLock oldLock)catch()
                                if oldElementMode != undefined do try(uv.setTVElementMode oldElementMode)catch()
                                restoreUVSelection selectionData
                            )

                            local axisText = if axisMode == #horizontal then "Horizontal" else "Vertical"
                            setStatus ("Auto: " + (successCount as string) + "/" + (totalCount as string) + " " + scopeLabel + " UV shells -> " + axisText + ".")
                            result = (successCount > 0)
                        )
                    )
                    else
                    (
                        -- MANUAL remains edge-driven: one selected reference edge per island.
                        if subMode != 2 then
                        (
                            messageBox "Manual mode uses selected UV edges. Switch the Unwrap UV Editor to EDGE mode, select one reference edge per island, then click H-Orient or V-Orient." title:"Unfold UV"
                            setStatus "Manual: Edge sub-object mode required."
                        )
                        else
                        (
                            local originalSelection = undefined
                            try(originalSelection = uv.getSelectedEdges())catch(originalSelection = undefined)

                            if originalSelection == undefined or originalSelection.isEmpty then
                            (
                                messageBox "Select one UV reference edge on each island you want to align." title:"Unfold UV"
                                setStatus "Manual: no UV edge selection."
                            )
                            else
                            (
                                local directRefs = buildDirectReferenceEdges originalSelection
                                local totalCount = directRefs.count
                                local successCount = 0

                                undo "Align UV" on
                                (
                                    for refEdge in directRefs do
                                    (
                                        if alignIsland refEdge axisMode do successCount += 1
                                    )
                                    try(uv.selectEdges originalSelection)catch()
                                )

                                local axisText = if axisMode == #horizontal then "Horizontal" else "Vertical"
                                setStatus ("Manual: " + (successCount as string) + "/" + (totalCount as string) + " islands -> " + axisText + ".")
                                result = (successCount > 0)
                            )
                        )
                    )
                )

                isBusy = false
                result
            )
        )

        ----------------------------------------------------------------------
        -- UNFOLD3D V4 - EXISTING UV SHELL BOUNDARIES ONLY
        ----------------------------------------------------------------------
        fn getUnfoldTargetIslands selectionData =
        (
            local allTopologyIslands = buildAllUVIslands()
            if allTopologyIslands == undefined or allTopologyIslands.count < 1 then #()
            else filterTopologyIslandsBySelection allTopologyIslands selectionData
        )

        -- Return the OPEN UV edges that form one shell's existing boundary.
        -- openEdgeSelect() has a long-standing behavior where the seed edge can
        -- remain in the selection, so we subtract each seed and union only the
        -- open edges discovered around it.  islandData[2] already contains the
        -- expected number of UV boundary edge pairs, allowing an early exit.
        fn getIslandOpenUVEdges islandData =
        (
            local openEdges = #{}
            if islandData == undefined or islandData.count < 3 then return openEdges
            if islandData[2] == undefined or islandData[2].count < 1 then return openEdges

            local faceSet = islandData[3]
            local shellEdges = #{}
            local expectedOpen = islandData[2].count

            try
            (
                uv.setTVSubObjectMode 3
                uv.selectFaces faceSet
                uv.faceToEdgeSelect()
                shellEdges = copy (uv.getSelectedEdges())
            )
            catch(shellEdges = #{})

            if shellEdges == undefined or shellEdges.isEmpty then return openEdges

            for edgeID in shellEdges while openEdges.numberSet < expectedOpen do
            (
                local seed = #{edgeID}
                try
                (
                    uv.setTVSubObjectMode 2
                    uv.selectEdges seed
                    uv.openEdgeSelect()
                    local discovered = copy (uv.getSelectedEdges())
                    if discovered != undefined do
                    (
                        discovered = discovered - seed
                        if not discovered.isEmpty do openEdges += discovered
                    )
                )
                catch()
            )

            openEdges
        )

        fn restoreIslandCenter islandData oldCenter =
        (
            if islandData == undefined or oldCenter == undefined then false
            else
            (
                local newCenter = centerFromVerts islandData[1]
                if newCenter == undefined then false
                else
                (
                    local offset = oldCenter - newCenter
                    if (distance oldCenter newCenter) > 0.00000001 then moveIslandVerts islandData[1] offset else true
                )
            )
        )

        fn getAllUVFaces =
        (
            local numFaces = 0
            try(numFaces = uv.numberPolygons())catch(numFaces = 0)
            local allFaces = #{}
            if numFaces > 0 do
            (
                allFaces.count = numFaces
                allFaces = -allFaces
            )
            allFaces
        )

        -- Unfold deliberately does NOT invent seams.  The last Auto Seam analysis
        -- scope is preferred after Preview/Apply so the selected preview edges do
        -- not accidentally reduce the solve to only faces touching those edges.
        fn getExplicitUnfoldFaceScope selectionData =
        (
            local node = activeUnwrapNode()
            if seamAnalysisValid and seamAnalysisNode == node and seamTargetFaces != undefined and not seamTargetFaces.isEmpty then
            (
                copy seamTargetFaces
            )
            else if selectionData != undefined and selectionData.count >= 4 and selectionData[1] == 3 and not selectionData[4].isEmpty then
            (
                copy selectionData[4]
            )
            else
            (
                getAllUVFaces()
            )
        )

        fn runUnfold3D optimizeOnly:false =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false
                local selectionData = undefined

                if ensureUnwrapReady() then
                (
                    selectionData = getCurrentSelectionAsVertices()
                    local faceSel = getExplicitUnfoldFaceScope selectionData

                    if faceSel == undefined or faceSel.isEmpty then
                    (
                        setStatus "Unfold: no faces available."
                    )
                    else
                    (
                        -- Keep the existing Unfold3D solve path, but do not require
                        -- a Peel/Pelt seam set first. Native Unfold3D can use existing
                        -- UV Map Seams (green seams) directly.
                        local canRun = true

                        if canRun do
                        (
                            local oldElementMode = undefined
                            local oldLock = undefined
                            try(oldElementMode = uv.getTVElementMode())catch(oldElementMode = undefined)
                            try(oldLock = uv.getLock())catch(oldLock = undefined)

                            try
                            (
                                local undoLabel = if optimizeOnly then "Optimize UVs" else "Unfold From Seams"
                                undo undoLabel on
                                (
                                    try(uv.setTVElementMode false)catch()
                                    try(uv.setLock false)catch()
                                    uv.setTVSubObjectMode 3
                                    uv.selectFaces faceSel

                                    if optimizeOnly then
                                    (
                                        uv.Unfold3DOptimize()
                                    )
                                    else
                                    (
                                        uv.Unfold3DSolve()
                                        uv.selectFaces faceSel
                                        if not UnfoldUV_StopPressed() do uv.Unfold3DOptimize()
                                    )

                                    if oldLock != undefined do try(uv.setLock oldLock)catch()
                                    if oldElementMode != undefined do try(uv.setTVElementMode oldElementMode)catch()
                                    if selectionData != undefined do restoreUVSelection selectionData
                                    try(uv.updateMap())catch()
                                    try(uv.invalidateView())catch()
                                    try(redrawViews())catch()
                                )
                                result = true
                                if optimizeOnly then
                                    setStatus ("Island Relaxation: " + (faceSel.numberSet as string) + " faces.")
                                else
                                    setStatus ("Unfold: " + (faceSel.numberSet as string) + " faces from explicit seams.")
                            )
                            catch
                            (
                                if oldLock != undefined do try(uv.setLock oldLock)catch()
                                if oldElementMode != undefined do try(uv.setTVElementMode oldElementMode)catch()
                                if selectionData != undefined do restoreUVSelection selectionData
                                result = false
                                tellUser ((if optimizeOnly then "Island Relaxation failed.

" else "Unfold failed.

") + getCurrentException()) title:"Unfold UV - Unfold"
                            )
                        )
                    )
                )

                if selectionData != undefined do restoreUVSelection selectionData
                isBusy = false
                result
            )
        )

        -- Convert the ACTIVE live UV component selection to texture polygons,
        -- WITHOUT promoting it to complete UV shells. Used by Straighten UV.
        fn getActiveSelectionFaces selectionData =
        (
            local faces = #{}
            if selectionData == undefined or selectionData.count < 5 then return faces

            local subMode = selectionData[1]
            try
            (
                case subMode of
                (
                    1:
                    (
                        if not selectionData[2].isEmpty do
                        (
                            uv.setTVSubObjectMode 1
                            uv.selectVertices selectionData[2]
                            uv.vertToFaceSelect()
                            faces = copy (uv.getSelectedFaces())
                        )
                    )
                    2:
                    (
                        if not selectionData[3].isEmpty do
                        (
                            uv.setTVSubObjectMode 2
                            uv.selectEdges selectionData[3]
                            uv.edgeToFaceSelect()
                            faces = copy (uv.getSelectedFaces())
                        )
                    )
                    3:
                    (
                        faces = copy selectionData[4]
                    )
                )
            )
            catch(faces = #{})

            faces
        )

        ----------------------------------------------------------------------
        -- Shared seam-pair helpers
        -- Used by the native seam worker mapper.
        ----------------------------------------------------------------------
        fn seamPairExists pair pairArray =
        (
            local found = false
            if pair != undefined and pair.count >= 2 do
            (
                for p in pairArray while not found do
                (
                    if p[1] == pair[1] and p[2] == pair[2] do found = true
                )
            )
            found
        )

        fn seamAppendUniquePair pair pairArray =
        (
            if pair != undefined and pair.count >= 2 and pair[1] > 0 and pair[2] > 0 do
            (
                if not (seamPairExists pair pairArray) do append pairArray pair
            )
            pairArray
        )


        ----------------------------------------------------------------------
        -- NATIVE AUTO SEAM - Feature-Aware professional planner
        --
        -- The external worker receives a temporary native-polygon OBJ.
        -- It returns geometry-vertex PAIRS for the selected structural edges.
        -- Generate/Preview do not modify the Max mesh or UV topology.
        ----------------------------------------------------------------------
        fn nativeAutoSeamFindWorker =
        (
            local candidates = #()
            local srcFile = undefined
            try(srcFile = getSourceFileName())catch(srcFile = undefined)
            if srcFile != undefined and srcFile != "" do append candidates ((getFilenamePath srcFile) + "RotateUV_AutoSeam.exe")
            try(append candidates ((getDir #userScripts) + "\\UnfoldUV\\RotateUV_AutoSeam.exe"))catch()
            try(append candidates ((getDir #scripts) + "\\UnfoldUV\\RotateUV_AutoSeam.exe"))catch()
            for p in candidates do if p != undefined and doesFileExist p do return p
            undefined
        )

        -- Geometry-index correspondence check. The native polygon corner IDs
        -- must use the SAME vertex numbering as snapshotAsMesh. Total area alone
        -- cannot detect a permutation of vertex indices.
        fn nativeAutoSeamComparePairs a b =
        (
            if a[1] < b[1] then -1
            else if a[1] > b[1] then 1
            else if a[2] < b[2] then -1
            else if a[2] > b[2] then 1
            else 0
        )

        fn nativeAutoSeamSortedHasPair sortedPairs a b =
        (
            local lo = if a < b then a else b
            local hi = if a < b then b else a
            local left = 1
            local right = sortedPairs.count
            local found = false
            while left <= right and not found do
            (
                local mid = (left + right) / 2 as integer
                local p = sortedPairs[mid]
                if p[1] == lo and p[2] == hi then found = true
                else if p[1] < lo or (p[1] == lo and p[2] < hi) then left = mid + 1
                else right = mid - 1
            )
            found
        )

        -- On a primitive or Editable Mesh, Unwrap shows bare triangles. Join them
        -- back over Max's hidden edges, as "Convert to Editable Poly" would, so the
        -- planner sees the same polygons. A group that does not close into one
        -- simple outline keeps its triangles.
        fn nativeAutoSeamJoinTriangles loops geomToMesh hiddenPairs =
        (
            local links = #()
            for i = 1 to loops.count do
            (
                for k = 1 to 3 do
                (
                    local a = geomToMesh[loops[i][k]]
                    local b = geomToMesh[loops[i][if k == 3 then 1 else k + 1]]
                    if nativeAutoSeamSortedHasPair hiddenPairs a b do append links #((if a < b then a else b), (if a < b then b else a), i, k)
                )
            )
            if links.count > 1 do qsort links nativeAutoSeamComparePairs
            local parent = for i = 1 to loops.count collect i
            local inner = #{}
            local i = 1
            while i < links.count do
            (
                local p = links[i]
                local q = links[i + 1]
                if p[1] == q[1] and p[2] == q[2] then
                (
                    inner[(p[3] - 1) * 3 + p[4]] = true
                    inner[(q[3] - 1) * 3 + q[4]] = true
                    local x = p[3]
                    local y = q[3]
                    while parent[x] != x do ( parent[x] = parent[parent[x]]; x = parent[x] )
                    while parent[y] != y do ( parent[y] = parent[parent[y]]; y = parent[y] )
                    if x < y then parent[y] = x
                    else parent[x] = y
                    i += 2
                )
                else i += 1
            )
            local members = #()
            for n = 1 to loops.count do
            (
                local x = n
                while parent[x] != x do x = parent[x]
                append members #(x, n)
            )
            if members.count > 1 do qsort members nativeAutoSeamComparePairs
            local joined = #()
            local nextOf = #()
            local first = 1
            while first <= members.count do
            (
                local last = first
                local root = members[first][1]
                while last < members.count and members[last + 1][1] == root do last += 1
                local outline = #()
                if last > first do
                (
                    local starts = #()
                    local simple = true
                    for n = first to last do
                    (
                        local t = members[n][2]
                        for k = 1 to 3 do
                        (
                            if not inner[(t - 1) * 3 + k] do
                            (
                                local a = loops[t][k]
                                if nextOf[a] != undefined then simple = false
                                else
                                (
                                    nextOf[a] = loops[t][if k == 3 then 1 else k + 1]
                                    append starts a
                                )
                            )
                        )
                    )
                    if simple and starts.count == (last - first + 3) do
                    (
                        local v = starts[1]
                        local going = true
                        while going do
                        (
                            append outline v
                            v = nextOf[v]
                            if v == undefined or v == starts[1] or outline.count > starts.count do going = false
                        )
                        if v != starts[1] or outline.count != starts.count do outline = #()
                    )
                    for a in starts do nextOf[a] = undefined
                )
                if outline.count > 3 then append joined outline
                else for n = first to last do append joined loops[members[n][2]]
                first = last + 1
            )
            joined
        )

        fn nativeAutoSeamExportExact outPath =
        (
            local node = activeUnwrapNode()
            if node == undefined then return #(false, "Select exactly one object with Unwrap UVW.", 0, 0)

            local m = undefined
            try(m = snapshotAsMesh node)catch(m = undefined)
            if m == undefined then return #(false, "Could not create a temporary mesh snapshot.", 0, 0)
            local nv = 0
            local nf = 0
            try(nv = getNumVerts m)catch(nv = 0)
            try(nf = getNumFaces m)catch(nf = 0)
            if nv < 3 or nf < 1 then
            (
                try(delete m)catch()
                return #(false, "The mesh has no usable triangles.", nv, nf)
            )

            local polyCount = 0
            try(polyCount = uv.numberPolygons())catch(polyCount = 0)
            if polyCount < 1 then
            (
                try(delete m)catch()
                return #(false, "Unwrap UVW has no geometry polygons.", nv, nf)
            )
            local refreshHint = "The mesh was probably changed after Unwrap UVW was added. Collapse the object to Editable Poly, add Unwrap UVW again, then run Auto Seam."
            local polygonLoops = #()
            local allGood = true
            local failure = ""
            local fanTris = 0
            local usedGeom = #{}
            local maxGeom = 0
            for f = 1 to polyCount while allGood do
            (
                UnfoldUV_StopCheck f
                local n = 0
                try(n = uv.numberPointsInFace f)catch(n = 0)
                -- Deleted polygons can stay in the list with no corners. The
                -- triangle count below still catches anything really missing.
                if n >= 3 do
                (
                    local vs = #()
                    for k = 1 to n while allGood do
                    (
                        local g = 0
                        try(g = uv.getVertexGeomIndexFromFace f k)catch(g = 0)
                        if g < 1 or g > (4 * nv + 1000) then
                        (
                            allGood = false
                            failure = "Unwrap gave no usable vertex for polygon " + (f as string) + ", corner " + (k as string) + " (index " + (g as string) + ", mesh has " + (nv as string) + " vertices).\n\n" + refreshHint
                        )
                        -- Primitives have collapsed polygons at their poles: two
                        -- neighbouring corners on one vertex. Keep that vertex once.
                        else if vs.count == 0 or vs[vs.count] != g do append vs g
                    )
                    if vs.count > 1 do if vs[1] == vs[vs.count] do deleteItem vs vs.count
                    if allGood do
                    (
                        local distinct = #{}
                        for g in vs do distinct[g] = true
                        if vs.count >= 3 and distinct.numberSet != vs.count do
                        (
                            allGood = false
                            failure = "Polygon " + (f as string) + " touches itself (the same vertex twice). Repair it or convert the object to Editable Poly, then try again."
                        )
                    )
                    if allGood and vs.count >= 3 do
                    (
                        append polygonLoops vs
                        fanTris += vs.count - 2
                        for g in vs do
                        (
                            usedGeom[g] = true
                            if g > maxGeom do maxGeom = g
                        )
                    )
                )
            )
            -- A fundamental mismatch here indicates a modifier-stack change.
            -- Refuse to emit misleading seam IDs instead of silently dropping cuts.
            if not allGood then
            (
                try(delete m)catch()
                return #(false, failure, nv, nf)
            )
            if fanTris < 1 then
            (
                try(delete m)catch()
                return #(false, "No triangulatable Unwrap geometry polygons.", nv, nf)
            )

            -- Matching aggregate polygon area does not prove vertex-index
            -- correspondence. Check triangle count AND every native polygon
            -- boundary against the evaluated mesh's actual triangle edges.
            -- The Max triangulation may choose different diagonals, so we do
            -- not require those diagonals to match the polygon fans.
            local realTris = 0
            for f = 1 to nf do
            (
                UnfoldUV_StopCheck f
                local tri = getFace m f
                if tri.x != tri.y and tri.y != tri.z and tri.z != tri.x do realTris += 1
            )
            if fanTris != realTris then
            (
                try(delete m)catch()
                return #(false, "Unwrap has " + (fanTris as string) + " triangles but the mesh has " + (realTris as string) + ".\n\n" + refreshHint, nv, nf)
            )
            local onlyTriangles = true
            for vs in polygonLoops while onlyTriangles do if vs.count != 3 do onlyTriangles = false
            local snapshotEdges = #()
            local usedMesh = #{}
            for f = 1 to nf do
            (
                UnfoldUV_StopCheck f
                local tri = getFace m f
                local a = tri.x as integer
                local b = tri.y as integer
                local c = tri.z as integer
                usedMesh[a] = true
                usedMesh[b] = true
                usedMesh[c] = true
                local abLo = if a < b then a else b
                local abHi = if a < b then b else a
                local bcLo = if b < c then b else c
                local bcHi = if b < c then c else b
                local caLo = if c < a then c else a
                local caHi = if c < a then a else c
                append snapshotEdges #(abLo, abHi, (onlyTriangles and not (getEdgeVis m f 1)))
                append snapshotEdges #(bcLo, bcHi, (onlyTriangles and not (getEdgeVis m f 2)))
                append snapshotEdges #(caLo, caHi, (onlyTriangles and not (getEdgeVis m f 3)))
            )
            qsort snapshotEdges nativeAutoSeamComparePairs
            -- Unwrap can keep numbers of vertices removed by a chamfer or
            -- delete, while the snapshot closes those gaps. Use the numbers as
            -- they are when they fit, otherwise line both lists up in order.
            -- Either way EVERY polygon edge must exist in the evaluated mesh.
            local geomToMesh = #()
            local badEdge = undefined
            local matched = false
            for attempt = 1 to 2 while not matched do
            (
                local usable = false
                local candidate = #()
                if attempt == 1 then
                (
                    if maxGeom <= nv do
                    (
                        usable = true
                        for g = 1 to maxGeom do candidate[g] = g
                    )
                )
                else if usedGeom.numberSet == usedMesh.numberSet then
                (
                    usable = true
                    local meshList = usedMesh as array
                    local rank = 0
                    for g = 1 to maxGeom do
                    (
                        if usedGeom[g] do rank += 1
                        candidate[g] = meshList[if rank < 1 then 1 else rank]
                    )
                )
                if usable do
                (
                    local miss = undefined
                    for vs in polygonLoops while miss == undefined do
                    (
                        for k = 1 to vs.count while miss == undefined do
                        (
                            local a = candidate[vs[k]]
                            local b = candidate[vs[if k == vs.count then 1 else k + 1]]
                            if not (nativeAutoSeamSortedHasPair snapshotEdges a b) do miss = #(vs[k], vs[if k == vs.count then 1 else k + 1])
                        )
                    )
                    if miss == undefined then
                    (
                        matched = true
                        geomToMesh = candidate
                        if attempt == 2 do format "[Unfold UV AutoSeam] Unwrap vertex numbers have gaps (highest %, mesh %): lined up by order and checked.\n" maxGeom nv
                    )
                    else if badEdge == undefined then badEdge = miss
                )
            )
            if not matched and badEdge == undefined do
            (
                try(delete m)catch()
                format "[Unfold UV AutoSeam] REJECTED: Unwrap uses % vertices (highest %), mesh uses % of %.\n" usedGeom.numberSet maxGeom usedMesh.numberSet nv
                return #(false, "Unwrap uses " + (usedGeom.numberSet as string) + " vertices but the mesh has " + (usedMesh.numberSet as string) + ".\n\n" + refreshHint, nv, nf)
            )
            -- Edges that Max hides inside one polygon: both triangles hide them.
            local hiddenPairs = #()
            if onlyTriangles and matched do
            (
                local i = 1
                while i <= snapshotEdges.count do
                (
                    local p = snapshotEdges[i]
                    local n = i
                    local hidden = p[3]
                    while n < snapshotEdges.count and snapshotEdges[n + 1][1] == p[1] and snapshotEdges[n + 1][2] == p[2] do
                    (
                        n += 1
                        if not snapshotEdges[n][3] do hidden = false
                    )
                    if hidden and n == i + 1 do append hiddenPairs p
                    i = n + 1
                )
            )
            snapshotEdges = #()
            if not matched then
            (
                try(delete m)catch()
                format "[Unfold UV AutoSeam] REJECTED: geometry vertex IDs differ from evaluated mesh (edge %-% missing).\n" badEdge[1] badEdge[2]
                return #(false, "Unwrap/snapshot geometry-index mismatch (missing edge " + (badEdge[1] as string) + "-" + (badEdge[2] as string) + "). No seams generated.\n\n" + refreshHint, nv, nf)
            )

            -- Guard against badly mismatched vertex numbering: compare the
            -- aggregate area of the snapshot triangles against face-loop fans
            -- assembled from the same snapshot vertex positions.
            local snapshotArea = 0.0
            for f = 1 to nf do
            (
                UnfoldUV_StopCheck f
                local tri = getFace m f
                local a = getVert m (tri.x as integer)
                local b = getVert m (tri.y as integer)
                local c = getVert m (tri.z as integer)
                snapshotArea += 0.5 * (length (cross (b-a) (c-a)))
            )
            -- A notched polygon has fan triangles that fold back, so its area is
            -- the length of their summed cross products, not the sum of lengths.
            local polyArea = 0.0
            local fanArea = 0.0
            for vs in polygonLoops do
            (
                local a = getVert m geomToMesh[vs[1]]
                local total = [0.0, 0.0, 0.0]
                for k = 2 to (vs.count - 1) do
                (
                    local b = getVert m geomToMesh[vs[k]]
                    local c = getVert m geomToMesh[vs[k + 1]]
                    local x = cross (b-a) (c-a)
                    total += x
                    fanArea += 0.5 * (length x)
                )
                polyArea += 0.5 * (length total)
            )
            local areaLimit = snapshotArea * 0.05
            if (snapshotArea <= 0.0 or polyArea <= 0.0 or ((abs (snapshotArea - polyArea)) > areaLimit and (abs (snapshotArea - fanArea)) > areaLimit)) then
            (
                try(delete m)catch()
                return #(false, "Snapshot/Unwrap polygon geometry mismatch. No seams generated.", nv, nf)
            )

            if hiddenPairs.count > 0 do
            (
                polygonLoops = nativeAutoSeamJoinTriangles polygonLoops geomToMesh hiddenPairs
                format "[Unfold UV AutoSeam] Primitive or mesh: % triangles joined into % polygons.\n" polyCount polygonLoops.count
            )

            local out = undefined
            try(out = createFile outPath)catch(out = undefined)
            if out == undefined then
            (
                try(delete m)catch()
                return #(false, "Could not create temporary OBJ.", nv, nf)
            )
            local writeOK = true
            try
            (
                -- Lines are numbered as in Unwrap, so seam IDs come back unchanged.
                for i = 1 to maxGeom do
                (
                    local p = getVert m geomToMesh[i]
                    format "v % % %\n" p.x p.y p.z to:out
                )
                for vs in polygonLoops do
                (
                    format "f" to:out
                    for g in vs do format " %" g to:out
                    format "\n" to:out
                )
            )
            catch(writeOK = false)
            try(close out)catch()
            try(delete m)catch()
            if not writeOK then
            (
                try(deleteFile outPath)catch()
                return #(false, "Could not export Unwrap native polygon topology.", nv, nf)
            )
            format "[Unfold UV AutoSeam] Native polygon OBJ export: % polygons, % geometry vertices, % fan triangles, file=%\n" polyCount nv fanTris outPath
            #(true, "Native polygon input, " + polyCount as string + " faces", nv, fanTris)
        )

        -- When the exact match fails: the best that can be read. Corners without a
        -- usable point are left out; the worker copes with whatever remains. Every
        -- seam still lies on a polygon edge of this Unwrap.
        fn nativeAutoSeamExportLoose outPath =
        (
            local node = activeUnwrapNode()
            local m = undefined
            if node != undefined do try(m = snapshotAsMesh node)catch(m = undefined)
            local nv = 0
            local nf = 0
            if m != undefined do
            (
                try(nv = getNumVerts m)catch(nv = 0)
                try(nf = getNumFaces m)catch(nf = 0)
            )
            local polyCount = 0
            try(polyCount = uv.numberPolygons())catch(polyCount = 0)
            if nv < 3 or polyCount < 1 then
            (
                if m != undefined do try(delete m)catch()
                #(false, "This object has no polygons to work on.", nv, nf)
            )
            else
            (
                local loops = #()
                local used = #{}
                local top = 0
                for f = 1 to polyCount do
                (
                    UnfoldUV_StopCheck f
                    local n = 0
                    try(n = uv.numberPointsInFace f)catch(n = 0)
                    local vs = #()
                    for k = 1 to n do
                    (
                        local g = 0
                        try(g = uv.getVertexGeomIndexFromFace f k)catch(g = 0)
                        if g >= 1 and g <= 4 * nv + 1000 do append vs g
                    )
                    if vs.count >= 3 do
                    (
                        append loops vs
                        for g in vs do
                        (
                            used[g] = true
                            if g > top do top = g
                        )
                    )
                )
                -- Point numbers as they are, or lined up in order where they have gaps.
                local place = #()
                if top <= nv then ( for g = 1 to top do place[g] = g )
                else
                (
                    local meshUsed = #{}
                    for f = 1 to nf do
                    (
                        local tri = getFace m f
                        meshUsed[tri.x as integer] = true
                        meshUsed[tri.y as integer] = true
                        meshUsed[tri.z as integer] = true
                    )
                    local list = meshUsed as array
                    local rank = 0
                    for g = 1 to top do
                    (
                        if used[g] do rank += 1
                        place[g] = list[if rank < 1 then 1 else if rank > list.count then list.count else rank]
                    )
                )
                local out = undefined
                local wrote = false
                if loops.count > 0 do try
                (
                    out = createFile outPath
                    for g = 1 to top do
                    (
                        local p = getVert m place[g]
                        format "v % % %\n" p.x p.y p.z to:out
                    )
                    for vs in loops do
                    (
                        format "f" to:out
                        for g in vs do format " %" g to:out
                        format "\n" to:out
                    )
                    wrote = true
                )
                catch(wrote = false)
                if out != undefined do try(close out)catch()
                try(delete m)catch()
                if wrote do format "[Unfold UV AutoSeam] Approximate export: % of % polygons\n" loops.count polyCount
                #(wrote, (if wrote then "approximate" else "The model could not be written to the temporary folder."), nv, nf)
            )
        )

        fn nativeAutoSeamExportOBJ outPath =
        (
            local answer = nativeAutoSeamExportExact outPath
            if not answer[1] do
            (
                format "[Unfold UV AutoSeam] Exact export not possible: %\n" answer[2]
                -- Modifiers above the Unwrap can change the mesh. Look below them.
                local node = activeUnwrapNode()
                local upper = #()
                if node != undefined do
                (
                    local below = false
                    for o in node.modifiers while not below do
                    (
                        if o == uv then below = true
                        else try(if o.enabled do append upper o)catch()
                    )
                    if not below do upper = #()
                )
                local problem = ""
                try
                (
                    if upper.count > 0 do
                    (
                        for o in upper do o.enabled = false
                        answer = nativeAutoSeamExportExact outPath
                    )
                    if not answer[1] do answer = nativeAutoSeamExportLoose outPath
                )
                catch(problem = getCurrentException())
                for o in upper do try(o.enabled = true)catch()
                if problem != "" do throw problem
            )
            answer
        )

        -- Runs the planner in the background and watches for Esc. Returns its exit
        -- code, or undefined when it was stopped.
        fn nativeAutoSeamRunWorker worker inPath outPath logPath extra:"" =
        (
            local code = -1
            local proc = undefined
            try(deleteFile outPath)catch()
            try
            (
                proc = dotNetObject "System.Diagnostics.Process"
                proc.StartInfo.FileName = worker
                proc.StartInfo.Arguments = "\"" + inPath + "\" \"" + outPath + "\"" + extra
                proc.StartInfo.WorkingDirectory = getFilenamePath worker
                proc.StartInfo.UseShellExecute = false
                proc.StartInfo.CreateNoWindow = true
                proc.Start()
            )
            catch(proc = undefined)
            if proc != undefined then
            (
                local stopped = false
                while not stopped and not proc.HasExited do
                (
                    if UnfoldUV_StopPressed() then
                    (
                        stopped = true
                        try(proc.Kill())catch()
                    )
                    else proc.WaitForExit 40
                )
                if stopped then code = undefined
                else try(code = proc.ExitCode)catch(code = -1)
                try(proc.Dispose())catch()
            )
            else
            (
                local cmd = "\"" + worker + "\" \"" + inPath + "\" \"" + outPath + "\"" + extra + " > \"" + logPath + "\" 2>&1"
                try(HiddenDOSCommand cmd startpath:(getFilenamePath worker) prompt:"Unfold UV - optimizing native seams..." exitCode:&code)catch(code = -999)
            )
            code
        )

        -- Sort pairs and drop duplicates.
        fn nativeAutoSeamUniquePairs pairs =
        (
            local sorted = for p in pairs collect p
            if sorted.count > 1 do qsort sorted nativeAutoSeamComparePairs
            local result = #()
            for p in sorted do
            (
                local n = result.count
                if n == 0 then append result p
                else if result[n][1] != p[1] or result[n][2] != p[2] do append result p
            )
            result
        )

        fn nativeAutoSeamReadResult resultPath =
        (
            local inp = undefined
            try(inp = openFile resultPath)catch(inp = undefined)
            if inp == undefined then return #(false, "Native worker did not create a readable seam result.", #(), 0, 0, 0)

            local first = readLine inp
            local ft = if first != undefined then filterString first " \t" else #()
            if ft.count < 2 or ft[1] != "RUVSEAM" then
            (
                try(close inp)catch()
                return #(false, "Malformed native seam result header.", #(), 0, 0, 0)
            )

            local pairs = #()
            local components = 0
            local failedComponents = 0
            local unmatchedTriangles = 0
            while not (eof inp) do
            (
                local line = readLine inp
                if line != undefined do
                (
                    local t = filterString line " \t"
                    if t.count > 0 do
                    (
                        case t[1] of
                        (
                            "COMPONENTS": if t.count >= 2 do components = t[2] as integer
                            "FAILED_COMPONENTS": if t.count >= 2 do failedComponents = t[2] as integer
                            "UNMATCHED_TRIANGLES": if t.count >= 2 do unmatchedTriangles = t[2] as integer
                            "SEAM":
                            (
                                if t.count >= 3 do
                                (
                                    local a = t[2] as integer
                                    local b = t[3] as integer
                                    local lo = if a < b then a else b
                                    local hi = if a < b then b else a
                                    if lo > 0 do append pairs #(lo,hi)
                                )
                            )
                        )
                    )
                )
            )
            try(close inp)catch()
            #(true, "", (nativeAutoSeamUniquePairs pairs), components, failedComponents, unmatchedTriangles)
        )

        -- Stage 3.1: record complete correspondence, not just the number of UV edges.
        -- The worker emits geometric vertex pairs. Unwrap UVW exposes the UV
        -- face/TV-edge representation, which may contain duplicated UV vertices.
        -- Never apply a truncated proposal as though it were a valid seam net.
        fn seamMapCoverageOK geomPairs =
        (
            if geomPairs == undefined or geomPairs.count == 0 then false
            else if seamMapGeomMatches < geomPairs.count then false
            else if seamMapExpectedTVPairs == 0 then false
            else (seamMapFoundTVPairs >= seamMapExpectedTVPairs)
        )

        -- On a complicated model a few planned edges may have no UV edge. The rest
        -- is still the best answer.
        fn seamMapUsable geomPairs =
        (
            if geomPairs == undefined or geomPairs.count == 0 then false
            else (seamMapFoundTVPairs > 0 and not seamSuggestedUVEdges.isEmpty)
        )

        -- ORIGINAL full search, unchanged. Used when the fast search is incomplete.
        fn nativeAutoSeamMapGeomPairsFull geomPairs =
        (
            seamSuggestedUVEdges = #{}
            seamMapGeomMatches = 0
            seamMapExpectedTVPairs = 0
            seamMapFoundTVPairs = 0
            if geomPairs == undefined or geomPairs.count < 1 then return 0

            local numFaces = 0
            try(numFaces = uv.numberPolygons())catch(numFaces = 0)
            if numFaces < 1 then return 0

            local targetFaces = #{}
            local candidateTVPairs = #()
            local matchedGeomPairs = #()
            for f = 1 to numFaces do
            (
                targetFaces[f] = true
                local n = 0
                try(n = uv.numberPointsInFace f)catch(n = 0)
                if n > 1 do
                (
                    for k = 1 to n do
                    (
                        local k2 = if k == n then 1 else k + 1
                        local g1 = 0
                        local g2 = 0
                        local tv1 = 0
                        local tv2 = 0
                        try(g1 = uv.getVertexGeomIndexFromFace f k)catch(g1 = 0)
                        try(g2 = uv.getVertexGeomIndexFromFace f k2)catch(g2 = 0)
                        if g1 > 0 and g2 > 0 and g1 != g2 do
                        (
                            local glo = if g1 < g2 then g1 else g2
                            local ghi = if g1 < g2 then g2 else g1
                            if seamPairExists #(glo,ghi) geomPairs do
                            (
                                seamAppendUniquePair #(glo,ghi) matchedGeomPairs
                                try(tv1 = uv.getVertexIndexFromFace f k)catch(tv1 = 0)
                                try(tv2 = uv.getVertexIndexFromFace f k2)catch(tv2 = 0)
                                if tv1 > 0 and tv2 > 0 and tv1 != tv2 do
                                (
                                    local tlo = if tv1 < tv2 then tv1 else tv2
                                    local thi = if tv1 < tv2 then tv2 else tv1
                                    seamAppendUniquePair #(tlo,thi) candidateTVPairs
                                )
                            )
                        )
                    )
                )
            )
            seamMapGeomMatches = matchedGeomPairs.count
            seamMapExpectedTVPairs = candidateTVPairs.count

            local allUVEdges = #{}
            try
            (
                uv.setTVSubObjectMode 3
                uv.selectFaces targetFaces
                uv.faceToEdgeSelect()
                allUVEdges = copy (uv.getSelectedEdges())
            )
            catch(allUVEdges = #{})

            local foundTVPairs = #()
            if not allUVEdges.isEmpty and candidateTVPairs.count > 0 do
            (
                local tested = 0
                for eid in allUVEdges do
                (
                    tested += 1
                    if (mod tested 50) == 0 do if UnfoldUV_StopPressed() do throw "stopped with Esc"
                    local edgeVerts = #()
                    try
                    (
                        -- Important: the conversion can leave the modifier in
                        -- vertex mode. Restore edge mode and clear old UV vertex
                        -- selections before inspecting EACH edge. Without this,
                        -- an edge can report >2 vertices and be silently skipped.
                        uv.setTVSubObjectMode 1
                        uv.selectVertices #{}
                        uv.setTVSubObjectMode 2
                        uv.selectEdges #{eid}
                        uv.edgeToVertSelect()
                        edgeVerts = uv.getSelectedVertices() as array
                    )
                    catch(edgeVerts = #())
                    if edgeVerts.count == 2 do
                    (
                        local lo = if edgeVerts[1] < edgeVerts[2] then edgeVerts[1] else edgeVerts[2]
                        local hi = if edgeVerts[1] < edgeVerts[2] then edgeVerts[2] else edgeVerts[1]
                        if seamPairExists #(lo,hi) candidateTVPairs do
                        (
                            seamSuggestedUVEdges[eid] = true
                            seamAppendUniquePair #(lo,hi) foundTVPairs
                        )
                    )
                )
            )
            seamMapFoundTVPairs = foundTVPairs.count
            seamTargetFaces = targetFaces
            seamSuggestedUVEdges.numberSet
        )

        -- FAST SEARCH ------------------------------------------------------
        -- Flat list per polygon: corner count, then geometry and UV index of
        -- every corner. Two equal lists mean identical UV topology.
        fn nativeAutoSeamReadLoops =
        (
            local loops = #()
            local numFaces = 0
            try(numFaces = uv.numberPolygons())catch(numFaces = 0)
            for f = 1 to numFaces do
            (
                local n = 0
                try(n = uv.numberPointsInFace f)catch(n = 0)
                append loops n
                for k = 1 to n do
                (
                    local g = 0
                    local tv = 0
                    try(g = uv.getVertexGeomIndexFromFace f k)catch(g = 0)
                    try(tv = uv.getVertexIndexFromFace f k)catch(tv = 0)
                    append loops g
                    append loops tv
                )
            )
            loops
        )

        fn nativeAutoSeamSameLoops a b =
        (
            local same = (a != undefined and b != undefined)
            if same do same = (a.count > 0 and a.count == b.count)
            if same do for i = 1 to a.count while same do if a[i] != b[i] do same = false
            same
        )

        -- Same answer as the full search, but only edges touching a proposed
        -- seam are inspected instead of every edge in the UV map.
        fn nativeAutoSeamMapGeomPairsFast geomPairs loops =
        (
            seamSuggestedUVEdges = #{}
            seamMapGeomMatches = 0
            seamMapExpectedTVPairs = 0
            seamMapFoundTVPairs = 0
            seamCacheTVVerts = #{}

            local wanted = nativeAutoSeamUniquePairs geomPairs
            local geomHits = #()
            local tvHits = #()
            local tvVerts = #{}
            local faceBA = #{}
            local faceIndex = 0
            local pos = 1
            while pos <= loops.count do
            (
                faceIndex += 1
                faceBA[faceIndex] = true
                local n = loops[pos]
                for k = 1 to n do
                (
                    local k2 = if k == n then 1 else k + 1
                    local g1 = loops[pos + 2 * k - 1]
                    local g2 = loops[pos + 2 * k2 - 1]
                    if g1 > 0 and g2 > 0 and g1 != g2 do
                    (
                        if nativeAutoSeamSortedHasPair wanted g1 g2 do
                        (
                            append geomHits (if g1 < g2 then #(g1,g2) else #(g2,g1))
                            local tv1 = loops[pos + 2 * k]
                            local tv2 = loops[pos + 2 * k2]
                            if tv1 > 0 and tv2 > 0 and tv1 != tv2 do
                            (
                                append tvHits (if tv1 < tv2 then #(tv1,tv2) else #(tv2,tv1))
                                tvVerts[tv1] = true
                                tvVerts[tv2] = true
                            )
                        )
                    )
                )
                pos += 1 + 2 * n
            )
            local tvPairs = nativeAutoSeamUniquePairs tvHits
            seamMapGeomMatches = (nativeAutoSeamUniquePairs geomHits).count
            seamMapExpectedTVPairs = tvPairs.count

            local found = #()
            local checkedEdges = 0
            if tvPairs.count > 0 do
            (
                local nearEdges = #{}
                try
                (
                    uv.setTVSubObjectMode 1
                    uv.selectVertices tvVerts
                    uv.vertToEdgeSelect()
                    nearEdges = copy (uv.getSelectedEdges())
                )
                catch(nearEdges = #{})
                checkedEdges = nearEdges.numberSet
                local tested = 0
                for eid in nearEdges do
                (
                    tested += 1
                    if (mod tested 50) == 0 do if UnfoldUV_StopPressed() do throw "stopped with Esc"
                    local edgeVerts = #()
                    try
                    (
                        -- Same per-edge sequence as the full search.
                        uv.setTVSubObjectMode 1
                        uv.selectVertices #{}
                        uv.setTVSubObjectMode 2
                        uv.selectEdges #{eid}
                        uv.edgeToVertSelect()
                        edgeVerts = uv.getSelectedVertices() as array
                    )
                    catch(edgeVerts = #())
                    if edgeVerts.count == 2 do
                    (
                        if nativeAutoSeamSortedHasPair tvPairs edgeVerts[1] edgeVerts[2] do
                        (
                            seamSuggestedUVEdges[eid] = true
                            append found (if edgeVerts[1] < edgeVerts[2] then #(edgeVerts[1],edgeVerts[2]) else #(edgeVerts[2],edgeVerts[1]))
                        )
                    )
                )
            )
            seamMapFoundTVPairs = (nativeAutoSeamUniquePairs found).count
            seamTargetFaces = faceBA
            seamCacheTVVerts = tvVerts
            format "[Unfold UV AutoSeam] Fast search: % edges checked, % / % UV seam edges found\n" checkedEdges seamMapFoundTVPairs seamMapExpectedTVPairs
            seamSuggestedUVEdges.numberSet
        )

        -- One read-back check that the remembered edges are still the seams.
        fn nativeAutoSeamCacheOK loops =
        (
            local ok = false
            if seamAnalysisValid and not seamSuggestedUVEdges.isEmpty and not seamCacheTVVerts.isEmpty do
            (
                if nativeAutoSeamSameLoops seamCacheLoops loops do
                (
                    try
                    (
                        uv.setTVSubObjectMode 1
                        uv.selectVertices #{}
                        uv.setTVSubObjectMode 2
                        uv.selectEdges seamSuggestedUVEdges
                        uv.edgeToVertSelect()
                        local now = copy (uv.getSelectedVertices())
                        ok = ((now - seamCacheTVVerts).isEmpty and (seamCacheTVVerts - now).isEmpty)
                    )
                    catch(ok = false)
                )
            )
            ok
        )

        -- Entry point for Generate and Apply. To time the original search, type
        --     UnfoldUV_SlowSeamSearch = true
        -- in the Listener; set it to false to return to the fast search.
        fn nativeAutoSeamMapGeomPairs geomPairs allowReuse:false =
        (
            local count = 0
            if geomPairs == undefined or geomPairs.count < 1 or ::UnfoldUV_SlowSeamSearch == true then
            (
                seamCacheLoops = undefined
                count = nativeAutoSeamMapGeomPairsFull geomPairs
            )
            else
            (
                -- "with redraw off" restores redraw by itself, even on an error.
                with redraw off
                (
                    local loops = nativeAutoSeamReadLoops()
                    if allowReuse and (nativeAutoSeamCacheOK loops) then
                    (
                        count = seamSuggestedUVEdges.numberSet
                        format "[Unfold UV AutoSeam] UVs unchanged since Analyse: % seam edges reused\n" count
                    )
                    else
                    (
                        seamCacheLoops = undefined
                        try(count = nativeAutoSeamMapGeomPairsFast geomPairs loops)
                        catch
                        (
                            seamMapFoundTVPairs = 0
                            if UnfoldUV_StopAsked do throw "stopped with Esc"
                        )
                        if seamMapCoverageOK geomPairs then seamCacheLoops = loops
                        else
                        (
                            format "[Unfold UV AutoSeam] Fast search incomplete: running the original full search\n"
                            count = nativeAutoSeamMapGeomPairsFull geomPairs
                        )
                    )
                )
            )
            count
        )

        fn runNativeAutoSeam =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false
                local selectionData = undefined

                if ensureUnwrapReady() then
                (
                    selectionData = getCurrentSelectionAsVertices()
                    local worker = nativeAutoSeamFindWorker()
                    if worker == undefined then
                    (
                        if quietMode then quietReason = "RotateUV_AutoSeam.exe was not found"
                        else messageBox (
                            "RotateUV_AutoSeam.exe was not found.\n\n" +
                            "Build V4.0.4 and place RotateUV_AutoSeam.exe beside this .ms/.mse file or in Scripts/UnfoldUV."
                        ) title:"Unfold UV - Auto Seam"
                        setStatus "AUTO SEAM: native worker not found."
                    )
                    else
                    (
                        format "[Unfold UV AutoSeam] Worker EXE path: %\n" worker
                        local tempDir = (getDir #temp) + "\\RotateUVAutoSeam\\"
                        makeDir tempDir all:true
                        local tag = (timestamp()) as string
                        local inPath = tempDir + "seam_" + tag + ".obj"
                        local outPath = tempDir + "seam_" + tag + ".seams"
                        local logPath = tempDir + "seam_" + tag + ".log"

                        local t0 = timeStamp()
                        local t1 = t0
                        local t2 = t0
                        setStatus "AUTO SEAM: exporting temporary mesh..."
                        local exp = #(false, "")
                        try(exp = nativeAutoSeamExportOBJ inPath)
                        catch(exp = #(false, getCurrentException()))
                        if not exp[1] then tellUser ("No seams: " + exp[2]) title:"Unfold UV - Auto Seam"
                        else
                        (
                            t1 = timeStamp()
                            setStatus "AUTO SEAM: planning Professional Minimal Seams..."
                            local exitCode = nativeAutoSeamRunWorker worker inPath outPath logPath
                            -- A crash gets a second try with the plain planner.
                            if exitCode != undefined do if exitCode != 0 or not doesFileExist outPath do
                            (
                                format "[Unfold UV AutoSeam] Worker exit code %, trying the plain planner\n" exitCode
                                exitCode = nativeAutoSeamRunWorker worker inPath outPath logPath extra:" --safe"
                            )
                            t2 = timeStamp()

                            if exitCode == undefined then setStatus "Stopped."
                            else if exitCode != 0 or not doesFileExist outPath then
                            (
                                local detail = "Worker exit code: " + exitCode as string
                                if doesFileExist logPath do detail += "\n\nLog: " + logPath
                                tellUser ("No seams: the planner did not finish. " + detail) title:"Unfold UV - Auto Seam"
                            )
                            else
                            (
                                local parsed = nativeAutoSeamReadResult outPath
                                if parsed[1] then
                                (
                                    seamSuggestedGeomPairs = parsed[3]
                                    local mappedCount = 0
                                    try(mappedCount = nativeAutoSeamMapGeomPairs seamSuggestedGeomPairs)
                                    catch
                                    (
                                        seamMapFoundTVPairs = 0
                                        seamSuggestedUVEdges = #{}
                                    )
                                    format "[Unfold UV AutoSeam] ANALYSE time: export % s, EXE % s, edge search % s, total % s\n" ((t1 - t0) / 1000.0) ((t2 - t1) / 1000.0) ((timeStamp() - t2) / 1000.0) ((timeStamp() - t0) / 1000.0)
                                    seamAnalysisNode = activeUnwrapNode()
                                    local nFaces = 0
                                    try(nFaces = uv.numberPolygons())catch(nFaces = 0)
                                    seamAnalysisFaceCount = nFaces
                                    seamAnalysisValid = (seamMapUsable seamSuggestedGeomPairs)
                                    format "[Unfold UV AutoSeam] Proposed geometric seams: %, UV preview edges: %, complete mapping: %\n" seamSuggestedGeomPairs.count mappedCount seamAnalysisValid
                                    result = seamAnalysisValid

                                    if seamAnalysisValid then
                                    (
                                        local warn = ""
                                        if parsed[5] > 0 do warn += " | " + parsed[5] as string + " component fail"
                                        if parsed[6] > 0 do warn += " | " + parsed[6] as string + " unmatched tri"
                                        setStatus ("AUTO SEAM: " + mappedCount as string + " Max edges | " + parsed[3].count as string + " structural cuts" + warn)
                                    )
                                    else
                                    (
                                        format "[Unfold UV AutoSeam] planned % edges, found % of % UV edges\n" seamSuggestedGeomPairs.count seamMapFoundTVPairs seamMapExpectedTVPairs
                                        seamSuggestedUVEdges = #{}
                                        if seamSuggestedGeomPairs.count == 0 then tellUser "This object needs no seams." title:"Unfold UV - Auto Seam"
                                        else tellUser "No seams: the planned edges were not found in the UVs. Your previous seams are kept." title:"Unfold UV - Auto Seam"
                                    )
                                )
                                else
                                (
                                    tellUser ("No seams: " + parsed[2]) title:"Unfold UV - Auto Seam"
                                )
                            )
                        )

                        try(deleteFile inPath)catch()
                        try(deleteFile outPath)catch()
                        if result do try(deleteFile logPath)catch()
                    )
                )

                if selectionData != undefined do
                (
                    restoreUVSelection selectionData
                    seamLeftoverEdges = copy selectionData[3]
                    seamShownEdges = undefined
                    seamHasCustom = false
                )
                isBusy = false
                result
            )
        )

        fn seamAnalyze =
        (
            runNativeAutoSeam()
        )

        fn seamSameEdges a b =
        (
            if a == undefined or b == undefined then false
            else ((a - b).isEmpty and (b - a).isEmpty)
        )

        fn seamNativeSeams =
        (
            local result = #{}
            try(result = copy (uv.getPeltSelectedSeams()))catch(result = #{})
            result
        )

        fn seamRememberShown edges pending =
        (
            seamShownEdges = if edges == undefined then undefined else copy edges
            seamShownLoops = nativeAutoSeamReadLoops()
            seamShownNode = activeUnwrapNode()
            seamShownNative = seamNativeSeams()
            seamShownPending = pending
        )

        fn seamPreview =
        (
            local node = activeUnwrapNode()
            if not seamAnalysisValid or seamAnalysisNode != node then
            (
                setStatus "Run Analyse Auto Seam first."
                false
            )
            else if not ensureUnwrapReady() then false
            else
            (
                local ok = true
                try
                (
                    -- Instant when the UVs are unchanged; after Unfold the same
                    -- seams have new UV edge numbers and are looked up again.
                    nativeAutoSeamMapGeomPairs seamSuggestedGeomPairs allowReuse:true
                    ok = seamMapUsable seamSuggestedGeomPairs
                    if ok do
                    (
                        uv.setTVSubObjectMode 2
                        uv.selectEdges seamSuggestedUVEdges
                        seamLeftoverEdges = undefined
                        seamHasCustom = false
                        seamRememberShown seamSuggestedUVEdges true
                        try(uv.setPeltAlwaysShowSeams true)catch()
                    )
                )
                catch(ok = false)
                if ok then setStatus ("Preview: " + seamSuggestedUVEdges.numberSet as string + " seam edges | add or remove edges, then Create Auto Seam.")
                else setStatus "Preview failed. Run Analyse Auto Seam again."
                ok
            )
        )

        -- Decide what Create means for the current selection.
        --   #auto  the Analyse result replaces the seams
        --   #set   the selection is an edit of what was shown: it is the seam set
        --   #add   the selection is a fresh pick: it joins the existing seams
        --   #none  nothing new is selected and custom seams must not be lost
        fn seamPlan selectionData =
        (
            local node = activeUnwrapNode()
            if seamShownNode != node do
            (
                seamShownEdges = undefined
                seamHasCustom = false
            )
            local plan = #(#auto, #{})
            if seamHasCustom do plan = #(#none, #{})

            local picked = #{}
            if selectionData != undefined and selectionData.count >= 3 do
                if selectionData[1] == 2 do picked = copy selectionData[3]

            if not picked.isEmpty and not (seamSameEdges picked seamLeftoverEdges) do
            (
                local leftover = false
                if seamShownEdges != undefined do
                (
                    -- Unfold and Stitch renumber UV edges. An untouched selection
                    -- from before that is stale, not a new pick.
                    if not (nativeAutoSeamSameLoops seamShownLoops (nativeAutoSeamReadLoops())) do
                    (
                        leftover = seamSameEdges picked seamShownEdges
                        seamShownEdges = undefined
                    )
                )
                if not leftover do
                (
                    if seamShownEdges == undefined then plan = #(#add, picked)
                    else if seamSameEdges picked seamShownEdges then
                    (
                        if seamHasCustom do plan = #(#set, picked)
                    )
                    else
                    (
                        -- Ctrl/Alt+click keeps most of the shown edges selected.
                        -- A plain click or a new window drops them.
                        local removed = (seamShownEdges - picked).numberSet
                        if removed * 2 <= seamShownEdges.numberSet then plan = #(#set, picked)
                        else if seamShownPending then plan = #(#set, seamShownEdges + picked)
                        else plan = #(#add, picked)
                    )
                )
            )
            plan
        )

        fn seamApply =
        (
            local node = activeUnwrapNode()
            local selectionData = undefined
            local plan = #(#none, #{})
            local ready = ensureUnwrapReady()
            if ready do
            (
                selectionData = getCurrentSelectionAsVertices()
                plan = seamPlan selectionData
            )
            local useAuto = (plan[1] == #auto)

            if not ready then false
            else if plan[1] == #none then
            (
                restoreUVSelection selectionData
                setStatus "Your seams are kept. Select edges to add, or run Analyse Auto Seam to start again."
                false
            )
            else if useAuto and (not seamAnalysisValid or seamAnalysisNode != node or seamSuggestedGeomPairs == undefined or seamSuggestedGeomPairs.count < 1) then
            (
                restoreUVSelection selectionData
                setStatus "Run Analyse Auto Seam or select seam edges first."
                false
            )
            else
            (
                local ok = true
                local confirmedCount = 0
                local allEdges = undefined
                local t0 = timeStamp()

                undo "Create Auto Seam" on
                (
                    try
                    (
                        -- Do NOT reset UVWs here: that destroys the current UV
                        -- topology. Only the Peel/Pelt seam set is changed.
                        local before = seamNativeSeams()
                        local seamEdges = plan[2]
                        if useAuto do
                        (
                            nativeAutoSeamMapGeomPairs seamSuggestedGeomPairs allowReuse:true
                            seamEdges = if seamMapUsable seamSuggestedGeomPairs then copy seamSuggestedUVEdges else #{}
                        )

                        if seamEdges.isEmpty then ok = false
                        else
                        (
                            -- Last moment to stop: nothing has been changed yet.
                            if UnfoldUV_StopPressed() do throw "stopped with Esc"
                            uv.setTVSubObjectMode 2
                            uv.selectEdges seamEdges
                            -- true replaces the seam set, false adds to it.
                            uv.peltEdgeSelToSeam (plan[1] != #add)
                            local now = seamNativeSeams()

                            -- Seams that must survive: all of them when adding;
                            -- when editing, any made with Max's own tools since.
                            local keep = #{}
                            if plan[1] == #add do keep = before
                            if plan[1] == #set and seamShownEdges != undefined and not seamShownPending do keep = before - seamShownNative
                            if not (keep - now).isEmpty do
                            (
                                uv.setPeltSelectedSeams (now + keep)
                                now = seamNativeSeams()
                            )
                            confirmedCount = now.numberSet
                            ok = (confirmedCount > 0 and (keep - now).isEmpty)

                            -- Every seam as UV edges, so it can be shown and edited.
                            if ok do
                            (
                                if useAuto or keep.isEmpty then allEdges = seamEdges
                                else if plan[1] == #add and seamShownEdges != undefined and not seamShownPending and (seamSameEdges before seamShownNative) then
                                    allEdges = seamShownEdges + seamEdges
                                else
                                (
                                    try
                                    (
                                        uv.setTVSubObjectMode 2
                                        uv.peltSeamToEdgeSel true
                                        allEdges = copy (uv.getSelectedEdges())
                                        if not (seamEdges - allEdges).isEmpty do allEdges = undefined
                                    )
                                    catch(allEdges = undefined)
                                )
                            )
                            try(uv.setPeltAlwaysShowSeams true)catch()
                            try(uv.updateMap())catch()
                            try(uv.invalidateView())catch()
                            try(redrawViews())catch()
                        )
                    )
                    catch
                    (
                        ok = false
                    )

                    if selectionData != undefined do restoreUVSelection selectionData
                    -- After a custom Create, leave every seam selected: Ctrl+click
                    -- adds and Alt+click removes from the complete set.
                    if ok do
                    (
                        if not useAuto do
                        (
                            seamHasCustom = true
                            seamLeftoverEdges = undefined
                            if allEdges != undefined do
                            (
                                try
                                (
                                    uv.setTVSubObjectMode 2
                                    uv.selectEdges allEdges
                                )
                                catch()
                            )
                        )
                        if useAuto do seamHasCustom = false
                        seamRememberShown allEdges false
                    )
                )

                local action = if useAuto then "Auto" else if plan[1] == #add then "Added" else "Edited"
                format "[Unfold UV AutoSeam] CREATE (%): % edges selected, % seams in total, % s\n" action (if useAuto then seamSuggestedUVEdges.numberSet else plan[2].numberSet) confirmedCount ((timeStamp() - t0) / 1000.0)
                if ok then
                    setStatus (action + ": " + confirmedCount as string + " seams in total. Now press Unfold Seam.")
                else
                (
                    tellUser "No seams were created. The UVs are unchanged." title:"Unfold UV - Auto Seam"
                )
                ok
            )
        )

        ----------------------------------------------------------------------
        -- PRO QUAD-GRID STRAIGHTENER
        --
        -- A valid patch must be topologically rectangular:
        --   * quads only
        --   * one simple boundary loop
        --   * exactly four grid corners
        --   * opposite boundary sides have matching segment counts
        --
        -- The target grid is axis-aligned, but row/column spacing is derived
        -- from corresponding 3D edge lengths when geometry lookup is available.
        -- Total current UV area is preserved approximately, so Straighten does
        -- not arbitrarily normalize the shell scale / texel density.
        ----------------------------------------------------------------------

        fn splitFaceSelectionUVComponents faceSel =
        (
            local components = #()
            if faceSel == undefined or faceSel.isEmpty then return components

            local numFaces = 0
            try(numFaces = uv.numberPolygons())catch(numFaces = 0)
            if numFaces < 1 then return components

            local faceAdj = for i = 1 to numFaces collect #{}
            local edgeRecords = #()

            for f in faceSel do
            (
                local nPts = 0
                try(nPts = uv.numberPointsInFace f)catch(nPts = 0)
                if nPts > 1 do
                (
                    local tvs = #()
                    for k = 1 to nPts do
                    (
                        local tv = 0
                        try(tv = uv.getVertexIndexFromFace f k)catch(tv = 0)
                        append tvs tv
                    )

                    for k = 1 to tvs.count do
                    (
                        local a = tvs[k]
                        local b = tvs[if k == tvs.count then 1 else k + 1]
                        if a > 0 and b > 0 and a != b do
                        (
                            local lo = if a < b then a else b
                            local hi = if a < b then b else a
                            append edgeRecords #(lo, hi, f)
                        )
                    )
                )
            )

            if edgeRecords.count > 0 do
            (
                qsort edgeRecords uvEdgeRecordCompare
                local i = 1
                while i <= edgeRecords.count do
                (
                    local lo = edgeRecords[i][1]
                    local hi = edgeRecords[i][2]
                    local j = i + 1
                    while j <= edgeRecords.count and edgeRecords[j][1] == lo and edgeRecords[j][2] == hi do j += 1

                    if (j - i) > 1 do
                    (
                        local baseFace = edgeRecords[i][3]
                        local r = i + 1
                        while r < j do
                        (
                            local otherFace = edgeRecords[r][3]
                            if otherFace != baseFace do
                            (
                                faceAdj[baseFace][otherFace] = true
                                faceAdj[otherFace][baseFace] = true
                            )
                            r += 1
                        )
                    )
                    i = j
                )
            )

            local visited = #{}
            for startFace in faceSel do
            (
                if not visited[startFace] do
                (
                    local queue = #(startFace)
                    local qi = 1
                    local comp = #{}
                    visited[startFace] = true

                    while qi <= queue.count do
                    (
                        local f = queue[qi]
                        qi += 1
                        comp[f] = true

                        for n in faceAdj[f] do
                        (
                            if faceSel[n] and not visited[n] do
                            (
                                visited[n] = true
                                append queue n
                            )
                        )
                    )
                    if not comp.isEmpty do append components comp
                )
            )
            components
        )

        fn gridGraphDistances startVert patchVerts vertAdj numVerts =
        (
            local dist = #()
            dist.count = numVerts
            local queue = #(startVert)
            local qi = 1
            dist[startVert] = 0

            while qi <= queue.count do
            (
                local v = queue[qi]
                qi += 1
                local nextD = dist[v] + 1
                if vertAdj[v] != undefined do
                (
                    for n in vertAdj[v] do
                    (
                        if patchVerts[n] and dist[n] == undefined do
                        (
                            dist[n] = nextD
                            append queue n
                        )
                    )
                )
            )
            dist
        )

        fn uvPolygonAreaFromTVs tvs =
        (
            if tvs == undefined or tvs.count < 3 then 0.0
            else
            (
                local sum = 0.0
                for k = 1 to tvs.count do
                (
                    local a = undefined
                    local b = undefined
                    try(a = uv.getVertexPosition 0 tvs[k])catch(a = undefined)
                    try(b = uv.getVertexPosition 0 tvs[if k == tvs.count then 1 else k + 1])catch(b = undefined)
                    if a != undefined and b != undefined do sum += (a.x * b.y) - (b.x * a.y)
                )
                abs(sum * 0.5)
            )
        )

        fn metricEdgeLength tvA tvB tvGeom geomMesh geomTM =
        (
            -- Prefer the real 3D edge length, but NEVER let a geometry lookup
            -- failure abort Straighten.  If anything is unavailable, fall back
            -- to the current UV edge length.
            local len = 0.0
            local usedGeom = false

            try
            (
                if geomMesh != undefined and tvGeom != undefined and
                   tvA >= 1 and tvB >= 1 and tvA <= tvGeom.count and tvB <= tvGeom.count do
                (
                    local gA = tvGeom[tvA]
                    local gB = tvGeom[tvB]
                    local meshVertCount = 0

                    -- Correct TriMesh vertex-count access for 3ds Max.
                    try(meshVertCount = getNumVerts geomMesh)
                    catch(try(meshVertCount = geomMesh.numverts)catch(meshVertCount = 0))

                    if gA != undefined and gB != undefined and
                       gA > 0 and gB > 0 and
                       meshVertCount > 0 and gA <= meshVertCount and gB <= meshVertCount do
                    (
                        try
                        (
                            local pA = getVert geomMesh gA
                            local pB = getVert geomMesh gB
                            if geomTM != undefined do
                            (
                                pA = pA * geomTM
                                pB = pB * geomTM
                            )
                            len = distance pA pB
                            usedGeom = len > 0.00000001
                        )
                        catch(usedGeom = false)
                    )
                )
            )
            catch(usedGeom = false)

            if not usedGeom do
            (
                local p1 = undefined
                local p2 = undefined
                try(p1 = uv.getVertexPosition 0 tvA)catch(p1 = undefined)
                try(p2 = uv.getVertexPosition 0 tvB)catch(p2 = undefined)
                if p1 != undefined and p2 != undefined do len = distance p1 p2
            )
            len
        )

        fn buildRectangularQuadGrid faceSel =
        (
            if faceSel == undefined or faceSel.isEmpty then return undefined

            local numVerts = 0
            try(numVerts = uv.NumberVertices())catch(numVerts = 0)
            if numVerts < 1 then return undefined

            local vertAdj = #()
            local boundaryAdj = #()
            local tvGeom = #()
            vertAdj.count = numVerts
            boundaryAdj.count = numVerts
            tvGeom.count = numVerts

            local patchVerts = #{}
            local edgeRecords = #()
            local faceTVs = #()
            local totalUVArea = 0.0

            for f in faceSel do
            (
                local nPts = 0
                try(nPts = uv.numberPointsInFace f)catch(nPts = 0)
                if nPts != 4 then return undefined

                local tvs = #()
                local geoms = #()
                for k = 1 to 4 do
                (
                    local tv = 0
                    local gv = 0
                    try(tv = uv.getVertexIndexFromFace f k)catch(tv = 0)
                    try(gv = uv.getVertexGeomIndexFromFace f k)catch(gv = 0)
                    if tv < 1 or tv > numVerts then return undefined
                    append tvs tv
                    append geoms gv
                    patchVerts[tv] = true
                    if gv > 0 and tvGeom[tv] == undefined do tvGeom[tv] = gv
                )
                append faceTVs tvs
                totalUVArea += uvPolygonAreaFromTVs tvs

                for k = 1 to 4 do
                (
                    local a = tvs[k]
                    local b = tvs[if k == 4 then 1 else k + 1]
                    if a == b then return undefined

                    if vertAdj[a] == undefined do vertAdj[a] = #{}
                    if vertAdj[b] == undefined do vertAdj[b] = #{}
                    vertAdj[a][b] = true
                    vertAdj[b][a] = true

                    local lo = if a < b then a else b
                    local hi = if a < b then b else a
                    append edgeRecords #(lo, hi, f)
                )
            )

            if edgeRecords.count < 4 then return undefined
            qsort edgeRecords uvEdgeRecordCompare

            local boundaryEdges = #()
            local i = 1
            while i <= edgeRecords.count do
            (
                local lo = edgeRecords[i][1]
                local hi = edgeRecords[i][2]
                local j = i + 1
                while j <= edgeRecords.count and edgeRecords[j][1] == lo and edgeRecords[j][2] == hi do j += 1
                local countSame = j - i

                if countSame == 1 then
                (
                    append boundaryEdges #(lo, hi)
                    if boundaryAdj[lo] == undefined do boundaryAdj[lo] = #{}
                    if boundaryAdj[hi] == undefined do boundaryAdj[hi] = #{}
                    boundaryAdj[lo][hi] = true
                    boundaryAdj[hi][lo] = true
                )
                else if countSame != 2 then
                (
                    return undefined
                )
                i = j
            )

            if boundaryEdges.count < 4 then return undefined

            local corners = #()
            for v in patchVerts do
            (
                local d = if vertAdj[v] == undefined then 0 else vertAdj[v].numberSet
                if d < 2 or d > 4 then return undefined
                if d == 2 do append corners v
            )
            if corners.count != 4 then return undefined

            -- Every boundary vertex must have exactly two boundary neighbors.
            for pair in boundaryEdges do
            (
                local a = pair[1]
                local b = pair[2]
                if boundaryAdj[a] == undefined or boundaryAdj[b] == undefined then return undefined
            )
            for v in patchVerts do
            (
                if boundaryAdj[v] != undefined and boundaryAdj[v].numberSet != 2 then return undefined
            )

            -- Trace the single boundary loop, starting at a corner.
            local startV = corners[1]
            local boundaryLoop = #(startV)
            local prevV = 0
            local curV = startV
            local safety = 0
            local closed = false

            while not closed and safety < (boundaryEdges.count + 4) do
            (
                safety += 1
                local nextV = 0
                for n in boundaryAdj[curV] while nextV == 0 do
                (
                    if n != prevV do nextV = n
                )
                if nextV == 0 then return undefined

                if nextV == startV then
                (
                    closed = true
                )
                else
                (
                    append boundaryLoop nextV
                    prevV = curV
                    curV = nextV
                )
            )
            if not closed or boundaryLoop.count != boundaryEdges.count then return undefined

            local cornerPos = #()
            for idx = 1 to boundaryLoop.count do
            (
                if (findItem corners boundaryLoop[idx]) > 0 do append cornerPos idx
            )
            if cornerPos.count != 4 or cornerPos[1] != 1 then return undefined

            local s1 = cornerPos[2] - cornerPos[1]
            local s2 = cornerPos[3] - cornerPos[2]
            local s3 = cornerPos[4] - cornerPos[3]
            local s4 = boundaryLoop.count - cornerPos[4] + cornerPos[1]
            if s1 < 1 or s2 < 1 or s1 != s3 or s2 != s4 then return undefined

            local A = boundaryLoop[cornerPos[1]]
            local B = boundaryLoop[cornerPos[2]]
            local C = boundaryLoop[cornerPos[3]]
            local D = boundaryLoop[cornerPos[4]]
            local W = s1
            local H = s4

            local dA = gridGraphDistances A patchVerts vertAdj numVerts
            local dB = gridGraphDistances B patchVerts vertAdj numVerts
            local dD = gridGraphDistances D patchVerts vertAdj numVerts

            local coords = #()
            coords.count = numVerts
            local cellToVert = #()
            cellToVert.count = (W + 1) * (H + 1)
            local cells = #{}

            for v in patchVerts do
            (
                if dA[v] == undefined or dB[v] == undefined or dD[v] == undefined then return undefined

                local rawI = (dA[v] - dB[v] + W) / 2.0
                local rawJ = (dA[v] - dD[v] + H) / 2.0
                local ii = floor(rawI + 0.5)
                local jj = floor(rawJ + 0.5)

                if abs(rawI - ii) > 0.001 or abs(rawJ - jj) > 0.001 then return undefined
                if ii < 0 or ii > W or jj < 0 or jj > H then return undefined

                local cellIndex = (jj * (W + 1)) + ii + 1
                if cells[cellIndex] then return undefined
                cells[cellIndex] = true
                cellToVert[cellIndex] = v
                coords[v] = [ii, jj, 0]
            )

            if patchVerts.numberSet != ((W + 1) * (H + 1)) or cells.numberSet != patchVerts.numberSet then return undefined

            #(patchVerts, faceSel, W, H, coords, cellToVert, tvGeom, totalUVArea, A, B, C, D)
        )

        fn rectangularizeQuadGrid faceSel =
        (
            local grid = buildRectangularQuadGrid faceSel
            if grid == undefined then return false

            local patchVerts = grid[1]
            local W = grid[3]
            local H = grid[4]
            local coords = grid[5]
            local cellToVert = grid[6]
            local tvGeom = grid[7]
            local totalUVArea = grid[8]
            local A = grid[9]
            local B = grid[10]
            local D = grid[12]

            local node = activeUnwrapNode()
            local geomMesh = undefined
            local geomTM = undefined
            if node != undefined do
            (
                try(geomMesh = snapshotAsMesh node)catch(geomMesh = undefined)
                try(geomTM = node.objectTransform)catch(geomTM = undefined)
            )

            local uLens = #()
            local vLens = #()

            for ii = 0 to (W - 1) do
            (
                local total = 0.0
                local count = 0
                for jj = 0 to H do
                (
                    local idx1 = (jj * (W + 1)) + ii + 1
                    local idx2 = idx1 + 1
                    local v1 = cellToVert[idx1]
                    local v2 = cellToVert[idx2]
                    if v1 != undefined and v2 != undefined do
                    (
                        local len = metricEdgeLength v1 v2 tvGeom geomMesh geomTM
                        if len > 0.00000001 do
                        (
                            total += len
                            count += 1
                        )
                    )
                )
                append uLens (if count > 0 then total / count else 1.0)
            )

            for jj = 0 to (H - 1) do
            (
                local total = 0.0
                local count = 0
                for ii = 0 to W do
                (
                    local idx1 = (jj * (W + 1)) + ii + 1
                    local idx2 = idx1 + (W + 1)
                    local v1 = cellToVert[idx1]
                    local v2 = cellToVert[idx2]
                    if v1 != undefined and v2 != undefined do
                    (
                        local len = metricEdgeLength v1 v2 tvGeom geomMesh geomTM
                        if len > 0.00000001 do
                        (
                            total += len
                            count += 1
                        )
                    )
                )
                append vLens (if count > 0 then total / count else 1.0)
            )

            local uCum = #(0.0)
            local vCum = #(0.0)
            for len in uLens do append uCum (uCum[uCum.count] + len)
            for len in vLens do append vCum (vCum[vCum.count] + len)

            local rawW = uCum[uCum.count]
            local rawH = vCum[vCum.count]
            if rawW <= 0.00000001 or rawH <= 0.00000001 then return false

            -- Preserve the patch's current UV area while adopting 3D-proportional
            -- row / column spacing. This keeps scale much more stable than forcing
            -- the raw world dimensions directly into UV space.
            local scale = 1.0
            if totalUVArea > 0.00000001 do scale = sqrt(totalUVArea / (rawW * rawH))
            for i = 1 to uCum.count do uCum[i] *= scale
            for i = 1 to vCum.count do vCum[i] *= scale

            local targetW = uCum[uCum.count]
            local targetH = vCum[vCum.count]
            local oldCenter = centerFromVerts patchVerts
            if oldCenter == undefined then return false

            local pA = uv.getVertexPosition 0 A
            local pB = uv.getVertexPosition 0 B
            local pD = uv.getVertexPosition 0 D
            local vecU = pB - pA
            local vecV = pD - pA

            -- Keep the grid's existing broad orientation: whichever topological
            -- axis already points more horizontally remains the horizontal axis.
            local uIsHorizontal = (abs vecU.x >= abs vecU.y)
            local signX = 1.0
            local signY = 1.0

            if uIsHorizontal then
            (
                if vecU.x < 0 do signX = -1.0
                if vecV.y < 0 do signY = -1.0
            )
            else
            (
                if vecV.x < 0 do signX = -1.0
                if vecU.y < 0 do signY = -1.0
            )

            local ok = true
            try
            (
                for v in patchVerts do
                (
                    local c = coords[v]
                    local ii = c.x as integer
                    local jj = c.y as integer
                    local oldP = uv.getVertexPosition 0 v
                    local newX = oldCenter.x
                    local newY = oldCenter.y

                    if uIsHorizontal then
                    (
                        newX = oldCenter.x + signX * (uCum[ii + 1] - (targetW * 0.5))
                        newY = oldCenter.y + signY * (vCum[jj + 1] - (targetH * 0.5))
                    )
                    else
                    (
                        newX = oldCenter.x + signX * (vCum[jj + 1] - (targetH * 0.5))
                        newY = oldCenter.y + signY * (uCum[ii + 1] - (targetW * 0.5))
                    )

                    uv.SetVertexPosition 0 v [newX, newY, oldP.z]
                )
            )
            catch(ok = false)

            ok
        )

        fn runStraightenUV =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false
                local selectionData = undefined

                if ensureUnwrapReady() then
                (
                    selectionData = getCurrentSelectionAsVertices()
                    local faceSel = getActiveSelectionFaces selectionData

                    if faceSel == undefined or faceSel.isEmpty then
                    (
                        setStatus "Straighten UV: select a quad-grid UV patch first."
                    )
                    else
                    (
                        local components = splitFaceSelectionUVComponents faceSel
                        local successCount = 0
                        local skippedCount = 0

                        undo "Straighten UV Grid" on
                        (
                            for comp in components while not (UnfoldUV_StopPressed()) do
                            (
                                local compOK = false
                                try(compOK = rectangularizeQuadGrid comp)catch(compOK = false)
                                if compOK then successCount += 1 else skippedCount += 1
                            )
                            restoreUVSelection selectionData
                            try(uv.updateMap())catch()
                            try(uv.invalidateView())catch()
                            try(redrawViews())catch()
                        )

                        result = successCount > 0
                        setStatus ("Straighten UV: " + (successCount as string) + " grid patch(es) | " + (skippedCount as string) + " skipped (non-grid).")

                        if successCount == 0 and not UnfoldUV_StopAsked do
                        (
                            tellUser "Straighten UV requires a rectangular quad-grid patch.\n\nThe selected UV faces must form one or more clean quad grids with four logical corners. Triangular, radial, branched or irregular topology is left unchanged." title:"Unfold UV - Straighten"
                        )
                    )
                )

                if selectionData != undefined do restoreUVSelection selectionData
                isBusy = false
                result
            )
        )

        fn runStraightenShell =
        (
            if isBusy then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false
                local selectionData = undefined

                if ensureUnwrapReady() then
                (
                    selectionData = getCurrentSelectionAsVertices()
                    local targetIslands = getUnfoldTargetIslands selectionData
                    local scopeText = selectionScopeLabel selectionData

                    if targetIslands.count < 1 then
                    (
                        setStatus "Straighten Shell: no UV shells found."
                    )
                    else
                    (
                        local successCount = 0
                        local skippedCount = 0

                        undo "Straighten UV Shells" on
                        (
                            for islandData in targetIslands while not (UnfoldUV_StopPressed()) do
                            (
                                local shellOK = false
                                try(shellOK = rectangularizeQuadGrid islandData[3])catch(shellOK = false)
                                if shellOK then successCount += 1 else skippedCount += 1
                            )

                            restoreUVSelection selectionData
                            try(uv.updateMap())catch()
                            try(uv.invalidateView())catch()
                            try(redrawViews())catch()
                        )

                        result = successCount > 0
                        setStatus ("Straighten Shell: " + (successCount as string) + "/" + (targetIslands.count as string) + " " + scopeText + " rectangular grid shells | " + (skippedCount as string) + " skipped.")
                    )
                )

                if selectionData != undefined do restoreUVSelection selectionData
                isBusy = false
                result
            )
        )

        ----------------------------------------------------------------------
        ----------------------------------------------------------------------

        -- V5.8: New icons are FRAMES in existing UnfoldUV_Yellow_Tools.png.
        -- First 14 frames, and all other PNGs, remain visually unchanged.
        fn v58SetupIcons =
        (
            local img = UnfoldUV_V51_FindAsset "UnfoldUV_Yellow_Tools.png"
            local msk = UnfoldUV_V51_FindAsset "UnfoldUV_Yellow_Tools_Mask.png"
            if img != "" and msk != "" do
            (
                btn_projPlanar.images = #(img, msk, 30, 15, 23, 15, 15, false, false)
                btn_projCylinder.images = #(img, msk, 30, 16, 24, 16, 16, false, false)
                btn_projSphere.images = #(img, msk, 30, 17, 25, 17, 17, false, false)
                btn_projBox.images = #(img, msk, 30, 18, 26, 18, 18, false, false)
                btn_selVertex.images = #(img, msk, 30, 19, 27, 19, 19, false, false)
                btn_selEdge.images = #(img, msk, 30, 20, 28, 20, 20, false, false)
                btn_selFace.images = #(img, msk, 30, 21, 29, 21, 21, false, false)
                btn_selElement.images = #(img, msk, 30, 22, 30, 22, 22, false, false)
            )
        )

        fn v58RefreshProjectionButtons =
        (
            btn_projPlanar.state = (v58ActiveProjection == 1)
            btn_projCylinder.state = (v58ActiveProjection == 2)
            btn_projSphere.state = (v58ActiveProjection == 3)
            btn_projBox.state = (v58ActiveProjection == 4)
        )

        fn v58RefreshSelectionButtons =
        (
            local v58Unwrap = resolveUnwrap()
            local v58Mode = 0
            local v58Elem = false
            if v58Unwrap != undefined do
            (
                try(v58Mode = v58Unwrap.getTVSubObjectMode())catch(v58Mode = 0)
                try(v58Elem = v58Unwrap.getTVElementMode())catch(v58Elem = false)
            )
            btn_selVertex.state = (v58Mode == 1)
            btn_selEdge.state = (v58Mode == 2)
            btn_selFace.state = (v58Mode == 3 and not v58Elem)
            btn_selElement.state = (v58Mode == 3 and v58Elem)
        )

        -- Follow the UV Editor when its mode changes there (keys 1 2 3 4 or its
        -- own buttons). Read-only: it never selects a modifier or changes a mode,
        -- so it cannot close the editor or alter a selection.
        fn v58SyncSelectionButtons =
        (
            if not isBusy do
            (
                local current = undefined
                local mode = 0
                local elem = false
                try(current = modPanel.getCurrentObject())catch(current = undefined)
                if current != undefined and (classOf current == Unwrap_UVW) do
                (
                    try(mode = current.getTVSubObjectMode())catch(mode = 0)
                    try(elem = current.getTVElementMode())catch(elem = false)
                )
                local want = #(mode == 1, mode == 2, (mode == 3 and not elem), (mode == 3 and elem))
                local buttons = #(btn_selVertex, btn_selEdge, btn_selFace, btn_selElement)
                for i = 1 to 4 do if buttons[i].state != want[i] do buttons[i].state = want[i]
            )
        )

        fn v58Projection requested =
        (
            uv = resolveUnwrap()
            if not (ensureUnwrapReady()) then
            (
                v58RefreshProjectionButtons()
                false
            )
            else
            (
                local nextMode = if v58ActiveProjection == requested then 0 else requested
                local worked = false
                try
                (
                    -- ensureUnwrapReady already made Unwrap UVW current if needed.
                    -- Setting it again closes the UV Editor.
                    uv.mappingMode nextMode
                    v58ActiveProjection = nextMode
                    worked = true
                )
                catch(format "UV Projection error: %\n" (getCurrentException()))
                v58RefreshProjectionButtons()
                if worked then
                (
                    if nextMode == 0 then
                    (
                        setStatus "Projection: off"
                    )
                    else
                    (
                        setStatus "Projection gizmo active"
                    )
                )
                else
                (
                    setStatus "Projection failed. Select UV faces in Unwrap UVW."
                )
                worked
            )
        )

        fn v58Selection mode =
        (
            uv = resolveUnwrap()
            if not (ensureUnwrapReady()) then
            (
                v58RefreshSelectionButtons()
                false
            )
            else
            (
                local worked = false
                try
                (
                    -- ensureUnwrapReady already made Unwrap UVW current if needed.
                    -- Setting it again closes the UV Editor.
                    if v58ActiveProjection != 0 do
                    (
                        uv.mappingMode 0
                        v58ActiveProjection = 0
                    )
                    uv.setTVSubObjectMode (if mode == 4 then 3 else mode)
                    uv.setTVElementMode (mode == 4)
                    worked = true
                )
                catch(format "UV Selection error: %\n" (getCurrentException()))
                v58RefreshProjectionButtons()
                v58RefreshSelectionButtons()
                if worked then
                (
                    local modeLabel = "UV mode"
                    if mode == 1 do modeLabel = "Vertex mode"
                    if mode == 2 do modeLabel = "Edge mode"
                    if mode == 3 do modeLabel = "Face mode"
                    if mode == 4 do modeLabel = "Element mode"
                    setStatus modeLabel
                )
                else
                (
                    setStatus "Selection mode unavailable."
                )
                worked
            )
        )

        ----------------------------------------------------------------------
        -- V5.9 UV Check and Auto UV
        ----------------------------------------------------------------------
        fn showCheckWindow headline =
        (
            local isOpen = false
            try(isOpen = rol_UnfoldUV_Check.open)catch()
            if not isOpen do
            (
                local sidePos = undefined
                try(sidePos = (getDialogPos rol_RotateUV) + [125, 0])catch()
                if sidePos == undefined then
                    createDialog rol_UnfoldUV_Check 236 214 style:#(#style_titlebar, #style_sysmenu, #style_toolwindow) parent:(windows.getMAXHWND()) lockWidth:true lockHeight:true
                else
                    createDialog rol_UnfoldUV_Check 236 214 pos:sidePos style:#(#style_titlebar, #style_sysmenu, #style_toolwindow) parent:(windows.getMAXHWND()) lockWidth:true lockHeight:true
            )
            try(rol_UnfoldUV_Check.showResult headline)catch(format "[Unfold UV] UV CHECK window: %\n" (getCurrentException()))
        )

        fn measureActiveUVs overlaps:true =
        (
            local node = activeUnwrapNode()
            local faces = UnfoldUV_V59_ReadFaces uv
            local positions = UnfoldUV_V59_ReadPositions uv faces
            local pts = if node == undefined then undefined else UnfoldUV_V59_ReadPoints node faces
            local measured = UnfoldUV_V59_Measure faces positions pts (UnfoldUV_V59_TextureSize()) overlaps:overlaps
            #(measured, faces, positions)
        )

        fn runUVCheck headline:"" =
        (
            if isBusy or autoRunning then false
            else
            (
                isBusy = true
                uv = resolveUnwrap()
                local result = false
                if ensureUnwrapReady() do
                (
                    setStatus "UV Check..."
                    try
                    (
                        local t0 = timeStamp()
                        local info = measureActiveUVs()
                        UnfoldUV_V59_Last = #(activeUnwrapNode(), uv, info[1], info[2].count)
                        result = true
                        format "[Unfold UV] UV CHECK: % polygons, % pieces, % s\n" info[2].count info[1][6] ((timeStamp() - t0) / 1000.0)
                    )
                    catch
                    (
                        format "[Unfold UV] UV CHECK error: %\n" (getCurrentException())
                        tellUser "The UVs could not be read." title:"Unfold UV - UV Check"
                    )
                )
                isBusy = false
                if result do
                (
                    -- Select what was found straight away; the window can narrow it down.
                    local r = UnfoldUV_V59_Last[3]
                    if not (r[1] + r[2] + r[3] + r[4]).isEmpty do UnfoldUV_V59_SelectProblem 5
                    showCheckWindow headline
                    setStatus "UV Check done."
                )
                result
            )
        )

        fn autoFindUnwrap node =
        (
            local found = 0
            for i = 1 to node.modifiers.count while found == 0 do if classOf node.modifiers[i] == Unwrap_UVW do found = i
            found
        )

        -- Give the object an Unwrap to work in. A flat base map underneath means
        -- it starts in one piece, so the only cuts are the planned seams.
        -- Returns "" or the reason it could not be done.
        -- Modifiers this tool put there itself.
        fn autoRemoveOwn node =
        (
            while node.modifiers.count > 0 and (node.modifiers[1].name == "Auto UV Base" or node.modifiers[1].name == "Auto UV Poly") do deleteModifier node 1
        )

        fn autoRemoveFresh node =
        (
            try
            (
                if node.modifiers.count >= 2 do if classOf node.modifiers[1] == Unwrap_UVW and node.modifiers[2].name == "Auto UV Base" do
                (
                    deleteModifier node 1
                    autoRemoveOwn node
                )
            )
            catch()
        )

        -- Collapsed triangles, as at the poles of some primitives.
        fn autoHasCollapsed node =
        (
            local found = false
            local m = undefined
            try
            (
                m = snapshotAsMesh node
                for f = 1 to getNumFaces m while not found do
                (
                    local tri = getFace m f
                    if tri.x == tri.y or tri.y == tri.z or tri.z == tri.x do found = true
                )
            )
            catch(found = false)
            if m != undefined do try(delete m)catch()
            found
        )

        fn autoPrepare node startAgain asPoly:false =
        (
            local reason = ""
            local index = autoFindUnwrap node
            local channel = 1
            undo "Auto UV" on
            (
                if startAgain and index > 1 then reason = "other modifiers sit above Unwrap UVW, so its old cuts were left alone"
                else
                (
                    if startAgain and index == 1 do
                    (
                        try(channel = node.modifiers[1].getMapChannel())catch(channel = 1)
                        deleteModifier node 1
                        autoRemoveOwn node
                        index = 0
                    )
                    if index == 0 do
                    (
                        -- With a polygon or edge level still active, new modifiers
                        -- would only affect the selected part of the mesh.
                        if selection.count == 1 and selection[1] == node do try(if subObjectLevel != undefined and subObjectLevel > 0 do subObjectLevel = 0)catch()
                        -- The same conversion as "Convert to Editable Poly", but as
                        -- a modifier, so the primitive keeps its settings.
                        if asPoly or (autoHasCollapsed node) do
                        (
                            local toPoly = Turn_to_Poly()
                            toPoly.name = "Auto UV Poly"
                            addModifier node toPoly
                        )
                        local flatMap = Uvwmap()
                        flatMap.maptype = 0
                        flatMap.mapChannel = channel
                        flatMap.name = "Auto UV Base"
                        addModifier node flatMap
                        local fresh = Unwrap_UVW()
                        addModifier node fresh
                        if channel != 1 do try(fresh.setMapChannel channel)catch()
                    )
                )
            )
            reason
        )

        -- Make this object's Unwrap the active one. Returns "" or what went wrong.
        -- The Modify panel can report its current modifier late, so its answer is
        -- only used to avoid opening an Unwrap twice (that closes the UV Editor).
        -- The real test is whether the Unwrap shows its polygons.
        fn autoActivate node =
        (
            if selection.count != 1 or selection[1] != node do select node
            local index = autoFindUnwrap node
            if selection.count != 1 then "other objects get selected with it (closed group?)"
            else if index == 0 then "the Unwrap UVW could not be added"
            else
            (
                local wanted = node.modifiers[index]
                local current = undefined
                try(current = modPanel.getCurrentObject())catch(current = undefined)
                local unwraps = 0
                for m in node.modifiers do if classOf m == Unwrap_UVW do unwraps += 1
                local opened = (current != undefined and (current == wanted or (unwraps == 1 and classOf current == Unwrap_UVW)))
                local polys = 0
                for attempt = 1 to 3 while polys < 1 do
                (
                    if not opened or attempt > 1 do
                    (
                        try(setCommandPanelTaskMode #modify)catch()
                        try(modPanel.setCurrentObject wanted)catch()
                    )
                    try(polys = wanted.numberPolygons())catch(polys = 0)
                    -- A new Unwrap can stay empty until Max has redrawn once.
                    if polys < 1 do
                    (
                        try(redrawViews())catch()
                        try(windows.processPostedMessages())catch()
                        try(polys = wanted.numberPolygons())catch(polys = 0)
                    )
                )
                uv = wanted
                -- Some Unwrap commands do nothing while the UV Editor is closed,
                -- so work the way an artist does: with it open.
                if polys > 0 do
                (
                    try(wanted.edit())catch()
                    try(windows.processPostedMessages())catch()
                )
                if polys > 0 then ""
                else
                (
                    format "[Unfold UV] AUTO UV: Unwrap of % shows no polygons. Panel reports %, mode %\n" node.name (try((modPanel.getCurrentObject()) as string)catch("nothing")) (try((getCommandPanelTaskMode()) as string)catch("?"))
                    "its Unwrap UVW opened but shows no polygons"
                )
            )
        )

        -- How many cuts in the UVs are not in the plan, and how many of the plan
        -- are not cut yet.
        fn autoCompareCuts =
        (
            local cuts = nativeAutoSeamUniquePairs (UnfoldUV_V59_CutEdges (UnfoldUV_V59_ReadFaces uv))
            local plan = if seamSuggestedGeomPairs == undefined then #() else seamSuggestedGeomPairs
            local extra = 0
            local missing = 0
            for c in cuts do if not (nativeAutoSeamSortedHasPair plan c[1] c[2]) do extra += 1
            for c in plan do if not (nativeAutoSeamSortedHasPair cuts c[1] c[2]) do missing += 1
            #(extra, missing)
        )

        -- Analyse. Returns "" or a reason. No seams at all is a valid answer: a
        -- flat or open sheet needs none.
        fn autoAnalyse =
        (
            quietReason = ""
            seamSuggestedGeomPairs = undefined
            local done = runNativeAutoSeam()
            if done then ""
            else if seamSuggestedGeomPairs != undefined and seamSuggestedGeomPairs.count == 0 then ""
            else if quietReason != "" then quietReason
            else "Auto Seam did not finish"
        )

        -- Create, with a second and third way in when Max ignores the first.
        fn autoCreate =
        (
            local worked = false
            for attempt = 1 to 3 while not worked and not UnfoldUV_StopAsked do
            (
                if attempt > 1 do
                (
                    try(setCommandPanelTaskMode #modify)catch()
                    -- Step out of the Unwrap and back in, so Max really reopens it.
                    if attempt == 2 do
                    (
                        local again = uv
                        try(modPanel.setCurrentObject (activeUnwrapNode()).baseObject)catch()
                        try(windows.processPostedMessages())catch()
                        try(modPanel.setCurrentObject again)catch()
                    )
                    if attempt == 3 do try(subObjectLevel = 2)catch()
                    try(uv.edit())catch()
                    try(redrawViews())catch()
                    try(windows.processPostedMessages())catch()
                )
                quietReason = ""
                worked = seamApply()
                if not worked do
                (
                    -- Same steps once more, in the open, to see which one is ignored.
                    local mode = 0
                    local picked = -1
                    local seams = -1
                    local trouble = ""
                    try
                    (
                        uv.setTVSubObjectMode 2
                        uv.selectEdges seamSuggestedUVEdges
                        mode = uv.getTVSubObjectMode()
                        picked = (uv.getSelectedEdges()).numberSet
                        uv.peltEdgeSelToSeam true
                        seams = (uv.getPeltSelectedSeams()).numberSet
                    )
                    catch(trouble = getCurrentException())
                    local panel = "nothing"
                    try(panel = (classOf (modPanel.getCurrentObject())) as string)catch()
                    format "[Unfold UV] AUTO UV Create try %: planned %, edge mode %, edges selected %, seams made %, panel shows %, level %, base % %\n" attempt seamSuggestedUVEdges.numberSet mode picked seams panel (try(subObjectLevel as string)catch("?")) (try((classOf (activeUnwrapNode()).baseObject) as string)catch("?")) trouble
                    quietReason = "Create made no seams (planned " + (seamSuggestedUVEdges.numberSet as string) + ", selected " + (picked as string) + ", made " + (seams as string) + ")"
                )
            )
            -- Last way: split the UVs along the planned edges. Unfold opens
            -- along existing cuts just as it does along seams.
            if not worked and not UnfoldUV_StopAsked do
            (
                local why = quietReason
                try
                (
                    undo "Auto UV" on
                    (
                        uv.setTVSubObjectMode 2
                        uv.selectEdges seamSuggestedUVEdges
                        uv.breakSelected()
                    )
                    local state = autoCompareCuts()
                    format "[Unfold UV] AUTO UV direct split: % planned seams still closed, % extra cuts\n" state[2] state[1]
                    worked = (state[2] < seamSuggestedGeomPairs.count)
                )
                catch(format "[Unfold UV] AUTO UV direct split: %\n" (getCurrentException()))
                quietReason = if worked then "" else why
            )
            worked
        )

        -- Seams and unfold for one object: #(worked, note).
        fn autoUnfoldObject node askFirst =
        (
            local hadUnwrap = (autoFindUnwrap node) > 0
            local renewed = false
            local note = autoPrepare node false
            local stopped = false
            if note == "" do note = autoActivate node
            if note == "" do note = autoAnalyse()
            -- A primitive that cannot be read is tried once more as a poly.
            if note != "" and not hadUnwrap and not UnfoldUV_StopAsked do
            (
                local why = note
                format "[Unfold UV] AUTO UV: % - trying again as poly\n" note
                note = autoPrepare node true asPoly:true
                if note == "" do note = autoActivate node
                if note == "" do note = autoAnalyse()
                if note != "" do note = why
            )
            if note == "" do
            (
                if (autoCompareCuts())[1] > 0 do
                (
                    local go = true
                    if askFirst do go = queryBox "This object already has cut UVs. Auto UV will replace them.\n\nContinue?" title:"Unfold UV - Auto UV" beep:false
                    if not go then
                    (
                        note = "cancelled, UVs left as they were"
                        stopped = true
                    )
                    else
                    (
                        renewed = true
                        note = autoPrepare node true
                        if note == "" do note = autoActivate node
                        if note == "" do note = autoAnalyse()
                    )
                )
            )
            if UnfoldUV_StopPressed() do note = "stopped with Esc"
            if note == "" do
            (
                quietReason = ""
                local worked = true
                if seamSuggestedGeomPairs.count > 0 do worked = autoCreate()
                -- An old Unwrap can refuse seams where a new one accepts them. Its
                -- UVs are in one piece here (cut ones were asked about above).
                if not worked and not renewed and not UnfoldUV_StopAsked do
                (
                    local why = quietReason
                    format "[Unfold UV] AUTO UV: this Unwrap accepts no seams, trying a new one\n"
                    note = autoPrepare node true asPoly:true
                    if note == "" do note = autoActivate node
                    if note == "" do note = autoAnalyse()
                    if note == "" then worked = autoCreate()
                    else quietReason = why + "; " + note
                    note = ""
                )
                if UnfoldUV_StopPressed() do worked = false
                if worked do
                (
                    worked = runUnfold3D optimizeOnly:false
                    -- Some Max versions only unfold while the UV Editor is open.
                    if worked do if (autoCompareCuts())[2] > 0 do
                    (
                        try(uv.edit())catch()
                        worked = runUnfold3D optimizeOnly:false
                        if worked do
                        (
                            -- A few seams left closed is still the best result there is.
                            local closed = (autoCompareCuts())[2]
                            if closed > 0 do format "[Unfold UV] AUTO UV: Unfold left % of % seams closed\n" closed seamSuggestedGeomPairs.count
                            if closed >= seamSuggestedGeomPairs.count do
                            (
                                worked = false
                                quietReason = "Unfold opened no seam"
                            )
                        )
                    )
                )
                if not worked do note = if quietReason != "" then quietReason else "Create or Unfold did not finish"
            )
            if UnfoldUV_StopAsked do
            (
                note = "stopped with Esc"
                stopped = true
            )
            #(note == "", note, stopped)
        )

        -- Move and scale every UV: p becomes (p - origin) * factor + target.
        fn autoTransform positions origin factor target =
        (
            undo "Auto UV" on with redraw off
            (
                for t = 1 to positions.count where positions[t] != undefined do
                (
                    local p = positions[t]
                    positions[t] = [(p.x - origin.x) * factor + target, (p.y - origin.y) * factor + target, p.z]
                    uv.setVertexPosition 0 t positions[t]
                )
            )
        )

        -- Same density on every piece, then pack. density is UV units per scene
        -- unit. Returns #(density after packing, width of the packed layout).
        fn autoDensityPack density =
        (
            local node = activeUnwrapNode()
            local faces = UnfoldUV_V59_ReadFaces uv
            local positions = UnfoldUV_V59_ReadPositions uv faces
            local pts = UnfoldUV_V59_ReadPoints node faces
            if pts == undefined do throw "the mesh and its Unwrap UVW no longer match"
            local grouped = UnfoldUV_V59_Pieces faces byVertex:true
            local flat = UnfoldUV_V59_Measure faces positions pts 2048 overlaps:false
            local total = 0.0
            for piece in flat[8] do total += piece[2]
            if total <= 0.0 do throw "the mesh has no surface area"
            local goal = if density == undefined then sqrt (0.5 / total) else density

            local uvArea = for i = 1 to grouped[2] collect 0.0
            local realArea = for i = 1 to grouped[2] collect 0.0
            local owner = #()
            for f = 1 to faces.count where grouped[1][f] > 0 do
            (
                local g = grouped[1][f]
                local ts = faces[f][2]
                local gs = faces[f][1]
                local o = positions[ts[1]]
                local c = pts[gs[1]]
                local s = 0.0
                local sum = [0.0, 0.0, 0.0]
                for k = 2 to ts.count - 1 do
                (
                    local a = positions[ts[k]]
                    local b = positions[ts[k + 1]]
                    s += 0.5 * ((a.x - o.x) * (b.y - o.y) - (b.x - o.x) * (a.y - o.y))
                    sum += cross (pts[gs[k]] - c) (pts[gs[k + 1]] - c)
                )
                uvArea[g] += abs s
                realArea[g] += 0.5 * (length sum)
                for t in ts do owner[t] = g
            )
            undo "Auto UV" on with redraw off
            (
                for t = 1 to positions.count where positions[t] != undefined do
                (
                    local g = owner[t]
                    if uvArea[g] > 0.0 and realArea[g] > 0.0 do
                    (
                        -- Pieces may land on each other here; packing separates them.
                        positions[t] = positions[t] * (goal * (sqrt (realArea[g] / uvArea[g])))
                        uv.setVertexPosition 0 t positions[t]
                    )
                )
            )

            local oldRescale = undefined
            try(oldRescale = uv.GetPackRescaleCluster())catch(oldRescale = undefined)
            try(uv.SetPackRescaleCluster false)catch()
            uv.setTVSubObjectMode 3
            uv.selectFaces #{}
            undo "Auto UV" on (uv.pack 3 spn_spacing.value false cb_arrRotate.checked true)
            if oldRescale != undefined do try(uv.SetPackRescaleCluster oldRescale)catch()

            positions = UnfoldUV_V59_ReadPositions uv faces
            local packed = UnfoldUV_V59_Measure faces positions pts 2048 overlaps:false
            local uvTotal = 0.0
            local origin = [1e30, 1e30, 0.0]
            local far = [-1e30, -1e30, 0.0]
            for piece in packed[8] do
            (
                uvTotal += piece[1]
                origin = [amin origin.x piece[3].x, amin origin.y piece[3].y, 0.0]
                far = [amax far.x piece[4].x, amax far.y piece[4].y, 0.0]
            )
            -- Measured, not assumed: some packers change the scale.
            #(sqrt (uvTotal / total), (amax (far.x - origin.x) (far.y - origin.y)), positions, origin)
        )

        fn autoUsableNode node =
        (
            local usable = false
            try
            (
                -- A spline counts only when it already carries an Unwrap UVW.
                usable = isValidNode node and not node.isHidden and not node.isFrozen
                if usable do usable = (autoFindUnwrap node) > 0 or (superClassOf node == GeometryClass and classOf node != TargetObject and canConvertTo node Editable_Mesh)
            )
            catch(usable = false)
            usable
        )

        fn autoShortText txt =
        (
            local parts = filterString txt "\r\n"
            local line = if parts.count > 0 then parts[parts.count] else ""
            if parts.count > 1 and line.count < 30 do line = parts[1] + " " + line
            line
        )

        fn runAutoUV =
        (
            if isBusy or autoRunning then false
            else
            (
                local before = for o in selection collect o
                local nodes = for o in before where autoUsableNode o collect o
                local go = true
                local replaceOld = true
                if nodes.count < 1 then
                (
                    tellUser "Select one or more mesh objects, then press Auto UV." title:"Unfold UV - Auto UV"
                    go = false
                )
                else if nodes.count == 1 then
                (
                    if seamHasCustom and seamShownNode == nodes[1] do
                        go = queryBox "You added seams by hand on this object. Auto UV plans new seams and replaces them.\n\nContinue?" title:"Unfold UV - Auto UV" beep:false
                )
                else
                (
                    local had = 0
                    for o in nodes do if (autoFindUnwrap o) > 0 do had += 1
                    if had > 0 do
                    (
                        local answer = yesNoCancelBox ((had as string) + " of " + (nodes.count as string) + " objects already have an Unwrap UVW.\n\nYes = unwrap them again, replacing their UVs\nNo = leave those alone and do only the others") title:"Unfold UV - Auto UV"
                        if answer == #cancel do go = false
                        if answer == #no do replaceOld = false
                    )
                )
                if go do if (nativeAutoSeamFindWorker()) == undefined do
                (
                    messageBox "RotateUV_AutoSeam.exe was not found. Place it beside this script or in Scripts/UnfoldUV." title:"Unfold UV - Auto UV"
                    go = false
                )

                if go do
                (
                    autoRunning = true
                    quietMode = true
                    local single = (nodes.count == 1)
                    local hadBefore = (autoFindUnwrap nodes[1]) > 0
                    local rows = #()
                    local jobs = #()
                    local doneMods = #()
                    local cancelled = false
                    local userStopped = false
                    local t0 = timeStamp()
                    -- No progress bar: Max locks its panels while one is showing.
                    local grouped = false
                    try
                    (
                        theHold.SuperBegin()
                        grouped = true
                    )
                    catch()
                    try(pushPrompt "Auto UV...")catch()
                    try
                    (
                        (
                            -- First pass: seams, unfold and a trial pack of each object.
                            for i = 1 to nodes.count while not cancelled do
                            (
                                local node = nodes[i]
                                try(replacePrompt ("Auto UV: " + (i as string) + " of " + (nodes.count as string) + "   " + node.name + "   (hold Esc to stop)"))catch()
                                local index = autoFindUnwrap node
                                local twin = if index > 0 then findItem doneMods node.modifiers[index] else 0
                                if twin > 0 then append rows #(node, "OK", "shares its UVs with another selected object")
                                else if index > 0 and not replaceOld then append rows #(node, "SKIPPED", "already had an Unwrap UVW")
                                else
                                (
                                    local outcome = #(false, "", false)
                                    try
                                    (
                                        outcome = autoUnfoldObject node single
                                        if outcome[1] do
                                        (
                                            append doneMods uv
                                            local info = undefined
                                            try(info = autoDensityPack undefined)
                                            catch(format "[Unfold UV] AUTO UV %: sizes not measured (%)\n" node.name (getCurrentException()))
                                            -- The density at which this object just fills 0 to 1.
                                            if info != undefined then append jobs #(node, info[1], info[2], info[1] / (info[2] + spn_spacing.value))
                                            else if not UnfoldUV_StopAsked do
                                            (
                                                -- Seams and unfold are fine; only the sizes are unknown.
                                                try
                                                (
                                                    uv.setTVSubObjectMode 3
                                                    uv.selectFaces #{}
                                                    undo "Auto UV" on (uv.pack 3 spn_spacing.value true cb_arrRotate.checked true)
                                                )
                                                catch()
                                                append rows #(node, "DONE", "unwrapped and packed, not measured")
                                            )
                                            if UnfoldUV_StopAsked do outcome = #(false, "stopped with Esc", true)
                                        )
                                    )
                                    catch(outcome = #(false, getCurrentException(), false))
                                    if UnfoldUV_StopAsked do outcome = #(false, "stopped with Esc", true)
                                    if outcome[3] do userStopped = true
                                    -- Leave a failed object as it was found.
                                    if not outcome[1] and index == 0 and isValidNode node do
                                    (
                                        autoRemoveFresh node
                                    )
                                    if not outcome[1] do append rows #(node, (if outcome[3] then "SKIPPED" else "FAILED"), autoShortText outcome[2])
                                )
                                if UnfoldUV_StopPressed() do cancelled = true
                            )

                            -- Esc stops the planning; finished objects are still put right.
                            UnfoldUV_StopAsked = false
                            -- Second pass: one density for all, so the largest object
                            -- fills its square and the others keep the same pixels.
                            local density = undefined
                            for j in jobs do if density == undefined or j[4] < density do density = j[4]
                            for i = 1 to jobs.count do
                            (
                                local job = jobs[i]
                                try
                                (
                                    local problem = autoActivate job[1]
                                    if problem != "" do throw problem
                                    local ratio = density / job[2]
                                    -- Spacing is in UV units, so a layout that shrinks a
                                    -- lot is packed again instead of scaled down.
                                    if ratio < 0.8 * (job[4] / job[2]) do autoDensityPack density
                                    local faces = UnfoldUV_V59_ReadFaces uv
                                    local positions = UnfoldUV_V59_ReadPositions uv faces
                                    local pts = UnfoldUV_V59_ReadPoints job[1] faces
                                    local now = UnfoldUV_V59_Measure faces positions pts 2048 overlaps:false
                                    local uvTotal = 0.0
                                    local total = 0.0
                                    local origin = [1e30, 1e30, 0.0]
                                    for piece in now[8] do
                                    (
                                        uvTotal += piece[1]
                                        total += piece[2]
                                        origin = [amin origin.x piece[3].x, amin origin.y piece[3].y, 0.0]
                                    )
                                    autoTransform positions origin (density / (sqrt (uvTotal / total))) (0.5 * spn_spacing.value)
                                    try(uv.updateMap())catch()
                                    try(uv.invalidateView())catch()

                                    local r = UnfoldUV_V59_Measure faces positions pts (UnfoldUV_V59_TextureSize())
                                    UnfoldUV_V59_Last = #(job[1], uv, r, faces.count)
                                    local outside = false
                                    for piece in r[8] do if piece[4].x > 1.001 or piece[4].y > 1.001 do outside = true
                                    local txt = (r[6] as string) + (if r[6] == 1 then " piece" else " pieces") + ", stretch " + (formattedPrint r[5] format:".2f")
                                    if not r[1].isEmpty do txt += ", " + (r[1].numberSet as string) + " flipped"
                                    if not r[2].isEmpty do txt += ", " + (r[2].numberSet as string) + " overlapping"
                                    if not r[3].isEmpty do txt += ", " + (r[3].numberSet as string) + " stretched"
                                    if not r[4].isEmpty do txt += ", " + (r[4].numberSet as string) + " tiny"
                                    if outside do txt += ", outside the UV square"
                                    local clean = r[1].isEmpty and r[2].isEmpty and r[3].isEmpty and r[4].isEmpty and not outside
                                    append rows #(job[1], (if clean then "OK" else "CHECK"), txt)
                                )
                                catch
                                (
                                    if not UnfoldUV_StopAsked then append rows #(job[1], "FAILED", autoShortText (getCurrentException()))
                                    else if single then
                                    (
                                        cancelled = true
                                        if not hadBefore do autoRemoveFresh job[1]
                                        append rows #(job[1], "SKIPPED", "stopped with Esc")
                                        userStopped = true
                                    )
                                    else append rows #(job[1], "DONE", "unwrapped; stopped before its size was matched")
                                )
                            )
                            if density != undefined do
                            (
                                local perCm = density * (UnfoldUV_V59_TextureSize()) * (UnfoldUV_V52_UnitScale 1)
                                format "[Unfold UV] AUTO UV density: % px/cm on a % texture\n" perCm (UnfoldUV_V59_TextureSize())
                            )
                        )
                    )
                    catch
                    (
                        format "[Unfold UV] AUTO UV error: %\n" (getCurrentException())
                        append rows #(nodes[1], "FAILED", autoShortText (getCurrentException()))
                    )
                    try(popPrompt())catch()
                    -- One object that already had UVs: put everything back as it was.
                    local goBack = (cancelled and single and hadBefore)
                    if grouped do
                    (
                        if goBack then try(theHold.SuperCancel())catch(try(theHold.SuperAccept "Auto UV")catch())
                        else try(theHold.SuperAccept "Auto UV")catch()
                    )
                    if cancelled do UnfoldUV_StopAsked = true
                    quietMode = false
                    autoRunning = false
                    for o in nodes do
                    (
                        local listed = false
                        for r in rows while not listed do if r[1] == o do listed = true
                        if not listed do append rows #(o, "SKIPPED", "stopped before this object")
                    )
                    for r in rows do format "[Unfold UV] AUTO UV %: % - %\n" r[2] (try(r[1].name)catch("?")) r[3]
                    format "[Unfold UV] AUTO UV total: % objects, % s\n" nodes.count ((timeStamp() - t0) / 1000.0)
                    UnfoldUV_V59_Rows = rows

                    if single then
                    (
                        if rows[1][2] == "OK" or rows[1][2] == "CHECK" then
                        (
                            try(uv.edit())catch()
                            if rows[1][2] == "CHECK" do UnfoldUV_V59_SelectProblem 5
                            showCheckWindow "Auto UV finished"
                            setStatus "Auto UV done."
                        )
                        else
                        (
                            if rows[1][2] == "DONE" then setStatus "Auto UV done."
                            else
                            (
                                setStatus "Auto UV stopped."
                                if not userStopped do tellUser ("Auto UV could not finish: " + rows[1][3]) title:"Unfold UV - Auto UV"
                            )
                        )
                    )
                    else
                    (
                        local still = for o in before where isValidNode o collect o
                        select still
                        setStatus "Auto UV done."
                        try(destroyDialog rol_UnfoldUV_Report)catch()
                        createDialog rol_UnfoldUV_Report 420 318 style:#(#style_titlebar, #style_sysmenu, #style_toolwindow) parent:(windows.getMAXHWND()) lockWidth:true lockHeight:true
                    )
                )
                go
            )
        )

        ----------------------------------------------------------------------
        -- Remembered settings. The timer saves them shortly after a change.
        ----------------------------------------------------------------------
        fn settingsFile = ((getDir #plugcfg) + "\\UnfoldUV.ini")

        fn settingsNow =
        (
            local s = #()
            append s #("Main", "Mode", rb_workMode.state as string)
            append s #("Main", "Rotate", cb_arrRotate.checked as string)
            append s #("Main", "Rescale", cb_arrRescale.checked as string)
            append s #("Main", "FillGaps", cb_fillGaps.checked as string)
            append s #("Main", "Space", spn_spacing.value as string)
            append s #("Main", "Angle", spn_customAngle.value as string)
            local isOpen = false
            try(isOpen = rol_UnfoldUV_Density.open)catch()
            if isOpen do
            (
                append s #("PixelDensity", "Width", rol_UnfoldUV_Density.spn_textureWidth.value as string)
                append s #("PixelDensity", "Height", rol_UnfoldUV_Density.spn_textureHeight.value as string)
                append s #("PixelDensity", "Unit", rol_UnfoldUV_Density.ddl_densityUnit.selection as string)
                append s #("PixelDensity", "Target", rol_UnfoldUV_Density.spn_targetDensity.value as string)
            )
            isOpen = false
            try(isOpen = rol_UnfoldUV_Stitch.open)catch()
            if isOpen do
            (
                append s #("Stitch", "Align", rol_UnfoldUV_Stitch.chk_stitchAlign.checked as string)
                append s #("Stitch", "Bias", rol_UnfoldUV_Stitch.spn_stitchBias.value as string)
                append s #("Stitch", "Scope", rol_UnfoldUV_Stitch.ddl_stitchScope.selection as string)
                append s #("Stitch", "MaxJoins", rol_UnfoldUV_Stitch.spn_maxJoins.value as string)
                append s #("Stitch", "Confirm", rol_UnfoldUV_Stitch.chk_confirmMulti.checked as string)
            )
            s
        )

        fn settingsSave =
        (
            local file = settingsFile()
            for s in settingsNow() do
            (
                if (getINISetting file s[1] s[2]) != s[3] do setINISetting file s[1] s[2] s[3]
            )
        )

        -- Every quarter second: compare only. Write once a change has settled.
        fn settingsWatch =
        (
            if not isBusy and not autoRunning do
            (
                local text = ""
                for s in settingsNow() do text += s[1] + s[2] + s[3] + "|"
                if text != settingsSaved do
                (
                    if text == settingsSeen do
                    (
                        settingsSave()
                        settingsSaved = text
                    )
                )
                settingsSeen = text
            )
        )

        fn settingsLoad =
        (
            local file = settingsFile()
            local v = getINISetting file "Main" "Mode"
            if v == "1" or v == "2" do rb_workMode.state = v as integer
            v = getINISetting file "Main" "Rotate"
            if v == "true" or v == "false" do cb_arrRotate.checked = (v == "true")
            v = getINISetting file "Main" "Rescale"
            if v == "true" or v == "false" do cb_arrRescale.checked = (v == "true")
            v = getINISetting file "Main" "FillGaps"
            if v == "true" or v == "false" do cb_fillGaps.checked = (v == "true")
            v = getINISetting file "Main" "Space"
            if v != "" do if (v as float) != undefined do spn_spacing.value = v as float
            v = getINISetting file "Main" "Angle"
            if v != "" do if (v as float) != undefined do spn_customAngle.value = v as float
        )

        -- Events
        ----------------------------------------------------------------------
        on chk_capture changed state do
        (
            if state then
            (
                if not captureIslands() do chk_capture.state = false
            )
            else
            (
                if not isBusy do
                (
                    clearCapture updateButton:false
                    setStatus "Capture cleared."
                )
            )
        )

        on rb_workMode changed newState do
        (
            if chk_capture.state do
            (
                clearCapture()
                setStatus "Mode changed - capture islands again."
            )
        )

        fn unfoldNow = (runUnfold3D optimizeOnly:false)
        fn relaxNow = (runUnfold3D optimizeOnly:true)
        on btn_autoUV pressed do runStoppable runAutoUV
        on btn_uvCheck pressed do runStoppable runUVCheck

        on btn_alignHoriz pressed do alignCurrentSelection #horizontal
        on btn_alignVert pressed do alignCurrentSelection #vertical
        on btn_alignBottom pressed do alignShellBounds #bottom
        on btn_alignTop pressed do alignShellBounds #top
        on btn_alignLeft pressed do alignShellBounds #left
        on btn_alignRight pressed do alignShellBounds #right

        on btn_arrangeHoriz pressed do arrangeAllUVIslands #horizontal
        on btn_arrangeVert pressed do arrangeAllUVIslands #vertical
        on btn_compactH pressed do arrangeCompactBlock #horizontal
        on btn_compactV pressed do nativePackTogether()
        on btn_rescaleNow pressed do rescaleCurrentIslands()

        on btn_pixelDensity pressed do
        (
            local densityIsOpen = false
            try(densityIsOpen = rol_UnfoldUV_Density.open)catch()
            if densityIsOpen then
                try(destroyDialog rol_UnfoldUV_Density)catch()
            else
            (
                local sidePos = undefined
                try(sidePos = (getDialogPos rol_RotateUV) + [125, 316])catch()
                if sidePos == undefined then
                    createDialog rol_UnfoldUV_Density 278 172 style:#(#style_titlebar, #style_sysmenu, #style_toolwindow) parent:(windows.getMAXHWND()) lockWidth:true lockHeight:true
                else
                    createDialog rol_UnfoldUV_Density 278 172 pos:sidePos style:#(#style_titlebar, #style_sysmenu, #style_toolwindow) parent:(windows.getMAXHWND()) lockWidth:true lockHeight:true
            )
        )


        -- V5.8 native UV projection (click same button twice to exit).
        on btn_projPlanar changed state do v58Projection 1
        on btn_projCylinder changed state do v58Projection 2
        on btn_projSphere changed state do v58Projection 3
        on btn_projBox changed state do v58Projection 4

        -- V5.8 UV selection modes; Element uses native get/setTVElementMode.
        on tmr_selectionSync tick do
        (
            try(v58SyncSelectionButtons())catch()
            try(settingsWatch())catch()
        )
        on btn_selVertex changed state do v58Selection 1
        on btn_selEdge changed state do v58Selection 2
        on btn_selFace changed state do v58Selection 3
        on btn_selElement changed state do v58Selection 4

        on btn_m90 pressed do rotatePro -90.0
        on btn_m45 pressed do rotatePro -45.0
        on btn_p45 pressed do rotatePro 45.0
        on btn_p90 pressed do rotatePro 90.0
        on btn_customAngle pressed do rotatePro spn_customAngle.value


        on btn_seamAnalyze pressed do runStoppable seamAnalyze
        on btn_seamPreview pressed do runStoppable seamPreview
        on btn_seamApply pressed do runStoppable seamApply
        on btn_unfold pressed do runStoppable unfoldNow
        on btn_optimize pressed do runStoppable relaxNow
        on btn_straightenUV pressed do runStoppable runStraightenUV
        on btn_straightenShell pressed do runStoppable runStraightenShell

        on btn_stitchTools pressed do
        (
            local stitchIsOpen = false
            try(stitchIsOpen = rol_UnfoldUV_Stitch.open)catch()
            if stitchIsOpen then
                try(destroyDialog rol_UnfoldUV_Stitch)catch()
            else
            (
                local sidePos = undefined
                try(sidePos = (getDialogPos rol_RotateUV) + [125, 0])catch()
                if sidePos == undefined then
                    createDialog rol_UnfoldUV_Stitch 252 199 style:#(#style_titlebar, #style_sysmenu, #style_toolwindow) parent:(windows.getMAXHWND()) lockWidth:true lockHeight:true
                else
                    createDialog rol_UnfoldUV_Stitch 252 199 pos:sidePos style:#(#style_titlebar, #style_sysmenu, #style_toolwindow) parent:(windows.getMAXHWND()) lockWidth:true lockHeight:true
            )
        )

        on rol_RotateUV close do
        (
            try(settingsSave())catch()
            try(destroyDialog rol_UnfoldUV_Check)catch()
            try(destroyDialog rol_UnfoldUV_Report)catch()
            try(destroyDialog rol_UnfoldUV_Stitch)catch()
            try(destroyDialog rol_UnfoldUV_Density)catch()
        )

        on btn_help pressed do
        (
            messageBox (
                "Unfold UV\n\n" +
                "CONTROL                     FUNCTION\n" +
                "Auto UV                      Seams, unfold, same density and pack. Works on all selected objects\n" +
                "Check                        Find and select flipped, overlapping, stretched or tiny UVs\n" +
                "Auto - Compact Fit           Best compact orientation per target shell\n" +
                "Manual - Selected Edge       Selected edge controls alignment\n" +
                "Capture Islands              Stores current shell scope for repeated rotation\n" +
                "H-Orient / V-Orient          Orient target shells horizontally / vertically\n" +
                "Bottom/Top/Left/Right Align  Align selected shell bounding edges; no selection = all shells\n" +
                "H-Row / V-Column             Simple row or column arrangement\n" +
                "Compact Block-H              Compact landscape arrangement\n" +
                "Pack Together                Native 3ds Max packing\n" +
                "Rescale                      Rescale target UV clusters now\n" +
                "Rotate option                Compact-orient before arranging\n" +
                "Rescale option               Normalize cluster scale before arranging\n" +
                "Fill Gaps                    Fit smaller/thinner shells into free spaces\n" +
                "Space                        UV-space gap between arranged shells\n" +
                "Rotate presets               -90, +90, -45, +45 degrees\n" +
                "UV Projection                Planar / Cylindrical / Spherical / Box\n" +
                "UV Selection                 Vertex / Edge / Face / Element\n" +
                "UV Projection                Native Planar/Cylinder/Sphere/Box gizmos\n" +
                "UV Selection                 Native Vertex/Edge/Face/Element modes\n" +
                "Analyse Auto Seam             Minimal Seams with automatic standard-geometry recognition\n" +
                "Preview Auto Seam             Select proposed internal seam edges\n" +
                "Create Auto Seam              Create the seams. Selected edges are added; remove with Alt+click\n" +
                "Unfold Seam                   Native LSCM solve from explicit seams\n" +
                "Island Relaxation             Gentle Unfold3D Optimize\n" +
                "Straighten UV                 Rectangularize selected quad-grid UV patches\n" +
                "Straighten Shell              Rectangularize complete selected quad-grid shells\n\n" +
                "PROFESSIONAL AUTO SEAM - SINGLE TOPOLOGY-AWARE MINIMAL-SEAM MODE\n" +
                "Workflow: Analyse Auto Seam -> Preview Auto Seam -> Create Auto Seam -> Unfold Seam. The seam workflow uses one automatic structural policy instead of user profiles. Hard-surface regions, rounded/tubular forms and freeform fallback are selected internally from geometry. Create Auto Seam directly replaces the Peel/Pelt seam set without resetting the current UV mapping; then 3ds Max Unfold3D opens the UVs from those seams. True open mesh boundaries are never proposed as seams.\n\n" +
                "STRAIGHTEN\n" +
                "Straighten UV detects clean rectangular quad-grid topology, finds four logical borders, then rebuilds a straight U/V grid using 3D-proportional spacing while preserving UV area and center. Straighten Shell applies the same solver to complete selected shells. Non-grid topology is skipped unchanged.\n\n" +
                "ESC\n" +
                "Press or hold Esc to stop Auto UV, Analyse, Preview, Create, Unfold, Relaxation, Straighten or Check.\n\n" +
                "ROTATION CENTER\n" +
                "Handled automatically: Island Center in Auto, Edge Center in Manual.\n\n" +
                "SELECTION SCOPE\n" +
                "With an active UV selection, only touched shells are processed.\n" +
                "With no active UV selection, Auto/Arrange process all UV shells.\n\n" +
                "Category: Unfold UV\n" +
                "Action name: Unfold UV\n" +
                "Created by akg_ai"
            ) title:"Unfold UV - Help"
        )

        on rol_RotateUV open do
        (
            -- Superseded fallback icon initialization omitted (V5.1 gold alignment icons load below).
            setupCompactHIcon()
            setupV51Icons()
            setupGoldThemeIcons()
            setupV55SeamUnfoldIcons()
            setupV57CustomAngleIcon()
            v58SetupIcons()
            v58RefreshProjectionButtons()
            v58RefreshSelectionButtons()
            local uiText = (dotNetClass "System.Drawing.Color").FromArgb 220 220 220
            local uiBack = (dotNetClass "System.Drawing.Color").FromArgb 68 68 68
            local smallFont = dotNetObject "System.Drawing.Font" "Segoe UI" 7.0
            lbl_optRotate.text = "Rotate"
            lbl_optRescale.text = "Rescale"
            lbl_optFillGaps.text = "Fill Gaps"
            for c in #(lbl_optRotate, lbl_optRescale, lbl_optFillGaps) do
            (
                c.textAlign = (dotNetClass "System.Drawing.ContentAlignment").MiddleLeft
                c.foreColor = uiText
                c.backColor = uiBack
                c.font = smallFont
            )
            lbl_status.textAlign = (dotNetClass "System.Drawing.ContentAlignment").MiddleLeft
            lbl_status.foreColor = uiText
            lbl_status.backColor = uiBack
            lbl_status.font = smallFont
            lbl_credit.text = "Credit : akg_ai"
            lbl_credit.textAlign = (dotNetClass "System.Drawing.ContentAlignment").MiddleRight
            lbl_credit.foreColor = (dotNetClass "System.Drawing.Color").FromArgb 145 145 145
            lbl_credit.backColor = (dotNetClass "System.Drawing.Color").FromArgb 68 68 68
            lbl_credit.font = dotNetObject "System.Drawing.Font" "Segoe UI" 6.5
            setStatus "Ready."
            try(settingsLoad())catch()
        )
    )

    -- V5.6 Stitch Tools. Exact same optional sidecar; no timer.
    rollout rol_UnfoldUV_Stitch "Unfold UV - Stitch Tools"
    (
        label lbl_help "FACE: Step / Multi     EDGE: Src / Tgt" pos:[10,5] width:239 height:14
        button btn_stitchProgressive "STEP" pos:[12,23] width:40 height:31 tooltip:"Progressive Stitch"
        button btn_stitchMulti "MULTI" pos:[74,23] width:40 height:31 tooltip:"Multi-Stitch"
        button btn_stitchSource "SRC" pos:[136,23] width:40 height:31 tooltip:"Stitch to Source"
        button btn_stitchTarget "TGT" pos:[198,23] width:40 height:31 tooltip:"Stitch to Target"
        label lbl_stitchStep "Step" pos:[10,56] width:44 height:14 align:#center
        label lbl_stitchMulti "Multi" pos:[73,56] width:43 height:14 align:#center
        label lbl_stitchSource "Source" pos:[132,56] width:48 height:14 align:#center
        label lbl_stitchTarget "Target" pos:[194,56] width:48 height:14 align:#center
        checkbox chk_stitchAlign "Align" pos:[12,76] width:62 height:16 checked:true tooltip:"Align"
        spinner spn_stitchBias "Bias:" pos:[88,76] width:153 fieldWidth:48 range:[0.0,1.0,0.5] type:#float scale:0.05 tooltip:"Bias"

        label lbl_stitchScope "Scope" pos:[12,102] width:41 height:14
        dropdownList ddl_stitchScope "" pos:[58,97] width:181 items:#("Direct Neighbors", "All Connected") selection:1 tooltip:"Stitch Scope"
        button btn_stitchPreview "Preview" pos:[12,125] width:108 height:23 tooltip:"Preview Stitch"
        button btn_stitchSetup "Settings" pos:[132,125] width:108 height:23 tooltip:"Stitch Settings"
        spinner spn_maxJoins "Max:" pos:[12,154] width:127 fieldWidth:41 range:[1,100,25] type:#integer scale:1 tooltip:"Max Joins"
        checkbox chk_confirmMulti "Confirm" pos:[169,155] width:71 height:16 checked:false tooltip:"Confirm"

        -- Quiet, single-line feedback: no separate results group/window.
        dotNetControl lbl_stitchStatus "System.Windows.Forms.Label" pos:[12,178] width:228 height:16

        on btn_stitchProgressive pressed do UnfoldUV_V56_Progressive chk_stitchAlign.checked spn_stitchBias.value
        on btn_stitchMulti pressed do UnfoldUV_V56_MultiStitch chk_stitchAlign.checked spn_stitchBias.value (ddl_stitchScope.selection == 2) spn_maxJoins.value chk_confirmMulti.checked
        on btn_stitchSource pressed do UnfoldUV_V51_NativeStitch chk_stitchAlign.checked 0.0 "to Source"
        on btn_stitchTarget pressed do UnfoldUV_V51_NativeStitch chk_stitchAlign.checked 1.0 "to Target"
        on btn_stitchPreview pressed do UnfoldUV_V56_Preview (ddl_stitchScope.selection == 2)
        on btn_stitchSetup pressed do UnfoldUV_V51_StitchDialog()
        on rol_UnfoldUV_Stitch open do
        (
            try
            (
                local file = (getDir #plugcfg) + "\\UnfoldUV.ini"
                local v = getINISetting file "Stitch" "Align"
                if v == "true" or v == "false" do chk_stitchAlign.checked = (v == "true")
                v = getINISetting file "Stitch" "Bias"
                if v != "" do if (v as float) != undefined do spn_stitchBias.value = v as float
                v = getINISetting file "Stitch" "Scope"
                if v == "1" or v == "2" do ddl_stitchScope.selection = v as integer
                v = getINISetting file "Stitch" "MaxJoins"
                if v != "" do if (v as integer) != undefined do spn_maxJoins.value = v as integer
                v = getINISetting file "Stitch" "Confirm"
                if v == "true" or v == "false" do chk_confirmMulti.checked = (v == "true")
            )
            catch()
            lbl_stitchStatus.text = "Ready."
            lbl_stitchStatus.autoSize = false
            lbl_stitchStatus.textAlign = (dotNetClass "System.Drawing.ContentAlignment").MiddleLeft
            lbl_stitchStatus.foreColor = (dotNetClass "System.Drawing.Color").FromArgb 230 230 230
            lbl_stitchStatus.backColor = (dotNetClass "System.Drawing.Color").FromArgb 68 68 68
            lbl_stitchStatus.font = dotNetObject "System.Drawing.Font" "Segoe UI" 7.5
            local iconFile = UnfoldUV_V51_FindAsset "UnfoldUV_V56_Stitch.png"
            local maskFile = UnfoldUV_V51_FindAsset "UnfoldUV_V56_Stitch_Mask.png"
            if iconFile != "" and maskFile != "" do
            (
                btn_stitchProgressive.images = #(iconFile, maskFile, 4, 1, 1, 1, 1, false, false)
                btn_stitchMulti.images = #(iconFile, maskFile, 4, 2, 2, 2, 2, false, false)
                btn_stitchSource.images = #(iconFile, maskFile, 4, 3, 3, 3, 3, false, false)
                btn_stitchTarget.images = #(iconFile, maskFile, 4, 4, 4, 4, 4, false, false)
            )
        )
    )

    -- V5.2 optional pixel/texel-density sidecar under ARRANGE.
    rollout rol_UnfoldUV_Density "Unfold UV - Pixel Density"
    (
        label lbl_densityHelp "Select UV shell(s) in the Edit UVWs window" pos:[9,6] width:259 height:14
        spinner spn_textureWidth "W:" pos:[10,27] width:121 fieldWidth:66 range:[16,32768,2048] type:#integer scale:1 tooltip:"Texture Width"
        spinner spn_textureHeight "H:" pos:[145,27] width:121 fieldWidth:66 range:[16,32768,2048] type:#integer scale:1 tooltip:"Texture Height"
        dropdownList ddl_densityUnit "Density unit:" pos:[10,54] width:111 items:#("px/cm", "px/m") selection:1 tooltip:"Density Unit"
        spinner spn_targetDensity "Target:" pos:[145,59] width:121 fieldWidth:64 range:[0.001,100000.0,10.24] type:#float scale:0.1 tooltip:"Target Density"
        label lbl_measured "Measured: --" pos:[10,88] width:258 height:15
        button btn_densityGet "Get Density" pos:[10,110] width:121 height:24 tooltip:"Get Density"
        button btn_densityApply "Apply Density" pos:[145,110] width:121 height:24 tooltip:"Apply Density"
        label lbl_densityStatus "Ready. Select a UV shell." pos:[10,143] width:260 height:20

        on rol_UnfoldUV_Density open do
        (
            try
            (
                local file = (getDir #plugcfg) + "\\UnfoldUV.ini"
                local v = getINISetting file "PixelDensity" "Width"
                if v != "" do if (v as integer) != undefined do spn_textureWidth.value = v as integer
                v = getINISetting file "PixelDensity" "Height"
                if v != "" do if (v as integer) != undefined do spn_textureHeight.value = v as integer
                v = getINISetting file "PixelDensity" "Unit"
                if v == "1" or v == "2" do ddl_densityUnit.selection = v as integer
                v = getINISetting file "PixelDensity" "Target"
                if v != "" do if (v as float) != undefined do spn_targetDensity.value = v as float
            )
            catch()
        )

        on btn_densityGet pressed do
        (
            local info = UnfoldUV_V52_Measure spn_textureWidth.value spn_textureHeight.value ddl_densityUnit.selection
            if info != undefined then
            (
                local unitLabel = if ddl_densityUnit.selection == 2 then " px/m" else " px/cm"
                lbl_measured.text = "Measured: " + (formattedPrint info[1] format:".3f") + unitLabel + "  (" + (info[2] as string) + " shells)"
                spn_targetDensity.value = info[1]
                UnfoldUV_V52_DensityReport "Density measured."
            )
        )
        on btn_densityApply pressed do
        (
            local done = UnfoldUV_V52_Apply spn_targetDensity.value spn_textureWidth.value spn_textureHeight.value ddl_densityUnit.selection
            if done do
            (
                local info = UnfoldUV_V52_Measure spn_textureWidth.value spn_textureHeight.value ddl_densityUnit.selection
                if info != undefined do
                (
                    local unitLabel = if ddl_densityUnit.selection == 2 then " px/m" else " px/cm"
                    lbl_measured.text = "Measured: " + (formattedPrint info[1] format:".3f") + unitLabel + "  (" + (info[2] as string) + " shells)"
                )
            )
        )
    )

    -- V5.9 result window of UV Check. One row per kind of problem.
    rollout rol_UnfoldUV_Check "Unfold UV - UV Check"
    (
        label lbl_head "" pos:[10,8] width:216 height:15
        label lbl_info "" pos:[10,25] width:216 height:15
        label lbl_row1 "" pos:[10,52] width:146 height:15
        button btn_row1 "Select" pos:[162,48] width:64 height:22 tooltip:"Select Flipped"
        label lbl_row2 "" pos:[10,78] width:146 height:15
        button btn_row2 "Select" pos:[162,74] width:64 height:22 tooltip:"Select Overlapping"
        label lbl_row3 "" pos:[10,104] width:146 height:15
        button btn_row3 "Select" pos:[162,100] width:64 height:22 tooltip:"Select Stretched"
        label lbl_row4 "" pos:[10,130] width:146 height:15
        button btn_row4 "Select" pos:[162,126] width:64 height:22 tooltip:"Select Tiny"
        button btn_all "Select All" pos:[10,156] width:105 height:24 tooltip:"Select All Problems"
        button btn_again "Check Again" pos:[121,156] width:105 height:24 tooltip:"Check Again"
        label lbl_foot "" pos:[10,190] width:216 height:15

        fn showResult headline =
        (
            local last = UnfoldUV_V59_Last
            if last != undefined do
            (
                local r = last[3]
                local names = #("Flipped", "Overlapping", "Stretched over 2x", "Tiny (under 4 px)")
                local rows = #(lbl_row1, lbl_row2, lbl_row3, lbl_row4)
                local buttons = #(btn_row1, btn_row2, btn_row3, btn_row4)
                local problems = 0
                for i = 1 to 4 do
                (
                    local n = r[i].numberSet
                    problems += n
                    rows[i].text = names[i] + ": " + (n as string)
                    buttons[i].enabled = (n > 0)
                )
                btn_all.enabled = (problems > 0)
                local mood = if problems == 0 then "No problems found" else "Needs a look (polygons):"
                lbl_head.text = if headline == "" then mood else headline + " - " + (toLower mood)
                lbl_info.text = (r[6] as string) + (if r[6] == 1 then " piece" else " pieces") + ", worst stretch " + (if r[9] then (formattedPrint r[5] format:".2f") + "x" else "unknown")
                lbl_foot.text = if not r[9] then "Mesh changed under Unwrap: no stretch" else if not r[7] then "Very dense: overlap check stopped early" else "Object: " + (try(last[1].name)catch("?"))
            )
        )

        fn pick which =
        (
            if not (UnfoldUV_V59_SelectProblem which) do lbl_foot.text = "The UVs changed. Press Check Again."
        )

        on btn_row1 pressed do pick 1
        on btn_row2 pressed do pick 2
        on btn_row3 pressed do pick 3
        on btn_row4 pressed do pick 4
        on btn_all pressed do pick 5
        on btn_again pressed do rol_RotateUV.runStoppable rol_RotateUV.runUVCheck
    )

    -- V5.9 report after Auto UV on several objects.
    rollout rol_UnfoldUV_Report "Unfold UV - Auto UV Report"
    (
        label lbl_head "" pos:[10,8] width:400 height:15
        listBox lst_rows "" pos:[10,28] width:400 height:18
        label lbl_foot "Click a line to select that object." pos:[10,294] width:290 height:15
        button btn_check "UV Check" pos:[318,288] width:92 height:24 tooltip:"UV Check"

        on rol_UnfoldUV_Report open do
        (
            -- Objects needing attention come first.
            local order = #("FAILED", "CHECK", "SKIPPED", "OK")
            local sorted = #()
            for state in order do for r in UnfoldUV_V59_Rows where r[2] == state do append sorted r
            UnfoldUV_V59_Rows = sorted
            lst_rows.items = for r in sorted collect (r[2] + "   " + (try(r[1].name)catch("deleted")) + "   " + r[3])
            lst_rows.selection = 0
            local counts = for state in order collect (for r in sorted where r[2] == state collect r).count
            lbl_head.text = (sorted.count as string) + " objects:  " + (counts[4] as string) + " OK,  " + (counts[2] as string) + " to check,  " + (counts[1] as string) + " failed,  " + (counts[3] as string) + " skipped"
            btn_check.enabled = false
        )

        on lst_rows selected i do
        (
            local node = undefined
            if i > 0 and i <= UnfoldUV_V59_Rows.count do node = UnfoldUV_V59_Rows[i][1]
            btn_check.enabled = (isValidNode node)
            if isValidNode node do select node
        )
        on btn_check pressed do rol_RotateUV.runStoppable rol_RotateUV.runUVCheck
    )

    -- Keep Unfold UV independent from the floating UV Editor.
    -- Parenting to the main 3ds Max window means closing Edit UVWs will not
    -- destroy this tool window.
    createDialog rol_RotateUV 116 803 \
        style:#(#style_titlebar, #style_sysmenu, #style_toolwindow) \
        parent:(windows.getMAXHWND()) lockWidth:true lockHeight:true

    -- Native 3ds Max CUI docking. The same compact tool can float or dock
    -- to the LEFT, RIGHT, TOP or BOTTOM by dragging it to a Max frame edge.
    try
    (
        cui.RegisterDialogBar rol_RotateUV \
            parent:(windows.getMAXHWND()) \
            style:#(#cui_dock_all, #cui_floatable, #cui_handles)
    )
    catch()

    RotateUV_MakeTopMost rol_RotateUV
)


-- Runtime loading is silent. The toolbar icon calls RotateUV_Open() on demand.
-- Existing older encrypted startup copies must be replaced or disabled separately.

-- SINGLE-FILE TEST ENTRY POINT
-- Running this editable .ms using Scripting > Run Script opens the tool.
-- When encrypted to .mse for the final click-only toolbar installer,
-- this check leaves loading silent; the toolbar launcher calls RotateUV_Open().
fn UnfoldUV_V57_OpenOnlyWhenEditable =
(
    local thisScript = getSourceFileName()
    if thisScript != undefined and thisScript != "" do
    (
        local extension = toLower (getFilenameType thisScript)
        local thisPath = toLower thisScript
        if extension == ".ms" and (findString thisPath "\\startup\\") == undefined and (findString thisPath "/startup/") == undefined do
        (
            RotateUV_Open()
        )
    )
)
UnfoldUV_V57_OpenOnlyWhenEditable()
