"""Writes the list of properties per class at the end of dump.lua.

    python tools/make_props.py API-Dump.json

API-Dump.json is Roblox's own description of its classes. Studio writes it:
    RobloxStudioBeta.exe -API API-Dump.json
Run this again when Roblox has added classes or properties that you miss in a dump.
"""
import json
import os
import re
import sys

DUMPER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "dump.lua")
BLOCK = re.compile(r"(Properties\.list = \[\[\nClass:Superclass:Properties\n).*?(\]\]\n)", re.S)

# classes that Instance.new cannot make but that sit in every game
ALSO = """Workspace Terrain Players Player PlayerGui PlayerScripts StarterPlayerScripts StarterCharacterScripts Lighting MaterialService
ReplicatedFirst ReplicatedStorage RobloxReplicatedStorage StarterGui StarterPack StarterPlayer SoundService Teams TextChatService TextSource
BubbleChatConfiguration ChannelTabsConfiguration ChatInputBarConfiguration ChatWindowConfiguration ProximityPromptService CollectionService
HttpService LocalizationService MarketplaceService PathfindingService PhysicsService RunService TeleportService TweenService UserInputService
GuiService VoiceChatService CloudLocalizationTable PackageLink Status TouchTransmitter""".split()
NOT_IN_A_GAME = re.compile(r"^(Plugin|Debugger|Studio|Test|Rendering)|ImportData$")

# read only, but worth having
READ_ONLY = {"AbsolutePosition", "AbsoluteSize", "AbsoluteRotation", "AbsoluteCanvasSize", "TimeLength", "PlaceVersion", "Occupant", "CurrentPage", "ViewportSize"}
# says the same as another property of the object
SAME = {
    "BasePart": {"Rotation", "Orientation", "Mass", "AssemblyLinearVelocity", "AssemblyAngularVelocity"},
    "Attachment": {"Rotation", "Orientation", "Axis", "SecondaryAxis", "WorldAxis", "WorldSecondaryAxis", "WorldCFrame"},
    "Workspace": {"DistributedGameTime"},
    "Humanoid": {"Jump"},
}
# facts about the person behind a player, no use for a dump of the game
PERSON = {"Player": {"AgeChecked", "CharacterAppearanceId", "HasRobloxSubscription", "HasVerifiedBadge", "Presence", "User"}}
EVERYWHERE = {"Parent", "ClassName", "Capabilities", "Sandboxed", "RootLocalizationTable", "AutoLocalize", "GuiState"}


def tags(entry):
    # a deprecated entry carries an object with the replacement instead of a word
    return {t if isinstance(t, str) else "Deprecated" for t in entry.get("Tags", [])}


def own_properties(cls):
    found = [m for m in cls["Members"] if m["MemberType"] == "Property"]
    names = []
    for m in found:
        name, marks, security = m["Name"], tags(m), m["Security"]
        read = security["Read"] if isinstance(security, dict) else security
        if read != "None" or marks & {"Deprecated", "Hidden", "NotScriptable"}:
            continue
        if "ReadOnly" in marks and name not in READ_ONLY:
            continue
        if name in EVERYWHERE or name in SAME.get(cls["Name"], ()) or name in PERSON.get(cls["Name"], ()):
            continue
        # TextureContent holds the same address as Texture, SkyboxUpContent as SkyboxUp and so on
        if name.endswith("Content") and m["ValueType"]["Name"] == "Content":
            continue
        names.append(name)
    return names


def main():
    with open(sys.argv[1], encoding="utf-8") as f:
        classes = {c["Name"]: c for c in json.load(f)["Classes"]}
    wanted = {n for n, c in classes.items() if "NotCreatable" not in tags(c) and not NOT_IN_A_GAME.search(n)}
    wanted |= {n for n in ALSO if n in classes}
    for name in list(wanted):  # a class has the properties of the classes above it too
        while name in classes:
            wanted.add(name)
            name = classes[name]["Superclass"]
    lines, count = [], 0
    for name in sorted(wanted):
        own = own_properties(classes[name])
        count += len(own)
        above = classes[name]["Superclass"]
        lines.append("%s:%s:%s\n" % (name, above if above in classes else "", ",".join(own)))
    with open(DUMPER, encoding="utf-8", newline="") as f:
        source = f.read()
    source, hits = BLOCK.subn(lambda m: m.group(1) + "".join(lines) + m.group(2), source)
    if hits != 1:
        sys.exit("dump.lua has no 'Properties.list = [[' block")
    with open(DUMPER, "w", encoding="utf-8", newline="") as f:
        f.write(source)
    print("%d classes, %d properties, %.1f KB" % (len(lines), count, sum(map(len, lines)) / 1000))


if __name__ == "__main__":
    main()
