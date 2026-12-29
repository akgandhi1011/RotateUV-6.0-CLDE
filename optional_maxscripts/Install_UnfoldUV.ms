/*
    Unfold UV - installer.

    Scripting > Run Script > this file. It copies everything sitting beside it
    into <user scripts>\UnfoldUV\, registers the toolbar macro, and reports
    exactly what it did in the Listener (F11). It opens nothing and changes no
    scene.

    It installs whatever is next to it, so the same file works for the editable
    .ms and for the encrypted .mse: if both are present the .mse wins, because
    an editable copy left on the path is the usual reason a "fixed" bug comes
    back.

    Re-running it is safe. Existing files are overwritten.

    Afterwards: Customize > Customize User Interface > Toolbars, category
    "TEST", drag "Unfold UV" onto a toolbar. The tool does not load at startup
    and the button loads it on first click.
*/
-- Wrapped in a function because "return" is only legal inside one; at the top
-- level of a bare ( ... ) block an early return is a runtime error.
fn UnfoldUV_RunInstaller =
(
    local here = undefined
    try(here = getFilenamePath (getSourceFileName()))catch(here = undefined)
    if here == undefined or here == "" do
    (
        messageBox "Could not determine this script's own folder.\n\nUse Scripting > Run Script rather than pasting into the Listener." \
            title:"Unfold UV installer"
        return false
    )

    local target = (getDir #userScripts) + "\\UnfoldUV\\"
    local macroDir = undefined
    try(macroDir = (getDir #userMacros) + "\\")catch(macroDir = undefined)

    local copied = 0
    local failed = #()
    local notes = #()

    fn uuiCopy src dst =
    (
        local ok = false
        try(ok = copyFile src dst)catch(ok = false)
        ok
    )

    format "\n--- Unfold UV installer ---\n"
    format "source: %\n" here
    format "target: %\n" target

    if not (doesFileExist target) do
    (
        try(makeDir target all:true)catch()
    )
    if not (doesFileExist target) do
    (
        messageBox ("Could not create:\n" + target) title:"Unfold UV installer"
        return false
    )

    -- The tool itself. Encrypted preferred; only one of the two is installed,
    -- so an old .ms cannot shadow a newer .mse later.
    local toolSrc = undefined
    if doesFileExist (here + "Unfold_UV.mse") then toolSrc = here + "Unfold_UV.mse"
    else if doesFileExist (here + "Unfold_UV.ms") then toolSrc = here + "Unfold_UV.ms"

    if toolSrc == undefined then
    (
        messageBox ("Neither Unfold_UV.mse nor Unfold_UV.ms is in:\n" + here) title:"Unfold UV installer"
        return false
    )
    else
    (
        local dst = target + (filenameFromPath toolSrc)
        if uuiCopy toolSrc dst then
        (
            copied += 1
            format "  tool      %\n" (filenameFromPath toolSrc)
        )
        else append failed (filenameFromPath toolSrc)

        -- Remove the other form if a previous install left it behind.
        local other = if (toLower (getFilenameType toolSrc)) == ".mse" then \
                        target + "Unfold_UV.ms" else target + "Unfold_UV.mse"
        if doesFileExist other do
        (
            try(deleteFile other; append notes ("removed older " + (filenameFromPath other)))catch()
        )
    )

    -- Icons. These must sit beside the tool; the script searches its own
    -- folder and the two UnfoldUV folders, never a subfolder.
    local icons = getFiles (here + "*.png")
    for f in icons do
    (
        if uuiCopy f (target + (filenameFromPath f)) then copied += 1
        else append failed (filenameFromPath f)
    )
    format "  icons     % copied\n" icons.count

    -- Worker. Optional here: the tool reports its absence clearly when Generate
    -- is pressed, and some sites deploy the EXE separately.
    if doesFileExist (here + "RotateUV_AutoSeam.exe") then
    (
        if uuiCopy (here + "RotateUV_AutoSeam.exe") (target + "RotateUV_AutoSeam.exe") then
        (
            copied += 1
            format "  worker    RotateUV_AutoSeam.exe\n"
        )
        else append failed "RotateUV_AutoSeam.exe"
    )
    else append notes "RotateUV_AutoSeam.exe was not beside this installer; copy it into the target folder before using Generate"

    -- Toolbar macro.
    if macroDir != undefined and doesFileExist (here + "UnfoldUV.mcr") then
    (
        if uuiCopy (here + "UnfoldUV.mcr") (macroDir + "UnfoldUV.mcr") then
        (
            copied += 1
            format "  macro     UnfoldUV.mcr -> %\n" macroDir
            try(fileIn (macroDir + "UnfoldUV.mcr"))catch(append notes "UnfoldUV.mcr copied but could not be evaluated; restart 3ds Max")
        )
        else append failed "UnfoldUV.mcr"
    )
    else if macroDir == undefined do append notes "could not locate the user macros folder; copy UnfoldUV.mcr there by hand"

    -- A stale worker earlier on the search path is silent and looks exactly
    -- like a seam-quality regression, so say so rather than let it happen.
    local strays = #()
    local probes = #()
    try(append probes ((getDir #userScripts) + "\\RotateUV_AutoSeam.exe"))catch()
    try(append probes ((getDir #scripts) + "\\RotateUV_AutoSeam.exe"))catch()
    try(append probes ((getDir #scripts) + "\\UnfoldUV\\RotateUV_AutoSeam.exe"))catch()
    for p in probes do
    (
        if doesFileExist p and (toLower p) != (toLower (target + "RotateUV_AutoSeam.exe")) do append strays p
    )

    -- The superseded macro registers a second button that cannot find the
    -- current script.
    local oldMcr = if macroDir != undefined then macroDir + "Rotate_UV_PRO_NATIVE_UNFOLD_V2.mcr" else undefined
    if oldMcr != undefined and doesFileExist oldMcr do
        append notes ("an older macro is still installed: " + oldMcr + " - delete it, or two Unfold UV buttons appear and one fails")

    format "  % file(s) copied\n" copied
    for n in notes do format "  note      %\n" n
    for f in failed do format "  FAILED    %\n" f
    for s in strays do format "  STRAY EXE %\n" s
    format "--- done ---\n"

    local msg = "Installed to:\n" + target + "\n\n" + (copied as string) + " file(s) copied."
    if failed.count > 0 do msg += "\n\n" + (failed.count as string) + " file(s) could not be copied. See the Listener (F11)."
    if strays.count > 0 do
        msg += "\n\nAnother RotateUV_AutoSeam.exe is on the search path and may be found first:\n" + strays[1] + "\n\nDelete the old copies."
    if notes.count > 0 do msg += "\n\nSee the Listener (F11) for notes."
    msg += "\n\nCustomize > Customize User Interface > Toolbars, category \"TEST\", drag \"Unfold UV\" onto a toolbar."

    messageBox msg title:"Unfold UV installer" beep:false
    true
)
UnfoldUV_RunInstaller()
