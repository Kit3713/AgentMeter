"""Expand only the repeated blocks of the stock Rainmeter skin at build time."""
from pathlib import Path
import shutil
import sys


HERE = Path(__file__).resolve().parent
PALETTES = (
    ("Brand to mono", "214,153,245"),
    ("Brand to gray", "171,182,198"),
    ("Mint", "71,232,192"),
    ("Sky", "95,185,255"),
    ("Amber", "255,182,82"),
    ("High contrast", "255,216,33"),
)


def fields():
    # Requiring the whole packet shape in every extraction prevents a prefix
    # from a truncated pipe from being interpreted as a successful refresh.
    words = "Place Condition Summary When Position".split()
    names = ["RequestKey", "Issued", "Deadline", "Eligible", *words, "NextPage", "Rows"]
    for n in range(1, 4):
        words.extend(f"{name}{n}" for name in ("Name", "Hint", "Value"))
        names.extend(f"{name}{n}" for name in ("Name", "Hint", "Value", "Marked", "Kind", "Col", "Line"))
    names.extend(("Observed", "PageCount"))
    for index, name in enumerate(names):
        fallback = "-" if name in words else "0"
        if name in words:
            capture = r"([a-zA-Z0-9 .,%<>:/_+-]{1,160})"
        elif name == "NextPage":
            capture = r"(10|[0-9])"
        elif name.startswith("Kind"):
            capture = r"([0-4])"
        else:
            capture = r"([0-9]{1,12})"
        prefix = rf"^~AM1\|(?:[^|\r\n]+\|){{{index}}}"
        suffix = rf"\|(?:[^|\r\n]+\|){{{len(names)-1-index}}}$"
        yield rf"""[{name}]
Measure=String
Group=Extract
String=~[Packet]
RegExpSubstitute=1
Substitute="{prefix}{capture}{suffix}":"\1","(?s)^~.*$":"{fallback}"
UpdateDivider=-1
DynamicVariables=1
"""
    for number in range(1, 4):
        yield f"""[TrackY{number}]
Measure=Calc
Formula=(([Col{number}]+[Line{number}]*10)/16)
Group=Status
DynamicVariables=1
"""


def colors():
    for number, (title, color) in enumerate(PALETTES):
        x = 225 + 21 * number
        yield f"""[Palette{number}]
Meter=Shape
X=({x}*#Scale#)
Y=(94*#Scale#)
Shape=Ellipse (10*#Scale#),(10*#Scale#),(6*#Scale#) | Fill Color {color} | StrokeWidth 0
Shape2=Ellipse (10*#Scale#),(10*#Scale#),(9*#Scale#) | Fill Color 0,0,0,1 | StrokeWidth 0
ToolTipText={title}
LeftMouseUpAction=[!SetVariable Palette {number}][!UpdateMeter *][!Redraw]
Hidden=(#Tab#<>1)
DynamicVariables=1
"""
    yield """[SelectedColor]
Meter=Shape
X=((225+21*#Palette#)*#Scale#)
Y=(94*#Scale#)
Shape=Ellipse (10*#Scale#),(10*#Scale#),(9*#Scale#) | Fill Color 0,0,0,0 | Stroke Color 240,245,255 | StrokeWidth 1
Hidden=(#Tab#<>1)
DynamicVariables=1
"""
    for value, command in ((0, "Show"), (1, "Hide")):
        yield f"""[Numbers{value}]
Meter=String
MeterStyle=Action
Text=%
X=(365*#Scale#)
Y=(104*#Scale#)
W=(24*#Scale#)
H=(25*#Scale#)
FontColor=#{'Accent' if value else 'Muted'}#
ToolTipText={command} percentages next to plan marks
Hidden=((#Tab#<>1)||(#Numbers#<>{value}))
LeftMouseUpAction=[!SetVariable Numbers {1-value}][!UpdateMeter *][!Redraw]
DynamicVariables=1
"""


def rows():
    for number in range(1, 4):
        y = 156 + 57 * (number - 1)
        inactive = f"([Live:0]=0)||([Rows]<{number})"
        margin = f"(24+48*[Marked{number}])"
        value = f"((#Numbers#=0)&&([Marked{number}]=1))"
        title = f"[Name{number}]"
        note = f"[Hint{number}]"
        tooltip = f"{title} / [Value{number}]"
        yield rf"""[Surface{number}]
Meter=Shape
Shape=Rectangle (15*#Scale#),({y}*#Scale#),(364*#Scale#),(52*#Scale#),(10*#Scale#) | Fill Color 31,45,63 | StrokeWidth 0
Hidden=({inactive})
DynamicVariables=1

[Logo{number}]
Meter=Image
ImageName=#@#Marks\#Palette#-[Kind{number}].png
ImageCrop=[Col{number}],[Line{number}],48,48,1
X=(21*#Scale#)
Y=({y+5}*#Scale#)
W=(42*#Scale#)
H=(42*#Scale#)
ToolTipText={tooltip} / {note}
Hidden=({inactive}||([Marked{number}]=0))
DynamicVariables=1

[Track{number}]
Meter=Image
ImageName=#@#Marks\Bar-#Palette#-[Kind{number}].png
ImageCrop=0,[TrackY{number}:0],296,3,1
X=(72*#Scale#)
Y=({y+47}*#Scale#)
W=(296*#Scale#)
H=(3*#Scale#)
ToolTipText={tooltip}
Hidden=({inactive}||([Marked{number}]=0))
DynamicVariables=1

[Label{number}]
Meter=String
MeterStyle=Type
FontFace=Segoe UI Semibold
FontSize=(11*#Scale#)
Text={title}
ToolTipText={tooltip}
X=({margin}*#Scale#)
Y=(({y+26}-(#Tab#=1 ? 10 : 0))*#Scale#)
W=((366-{margin}-({value} ? 0 : 106))*#Scale#)
Hidden=({inactive})
DynamicVariables=1

[Detail{number}]
Meter=String
MeterStyle=Type
FontColor=#Muted#
FontSize=(9*#Scale#)
Text={note}
ToolTipText={tooltip} / {note}
X=({margin}*#Scale#)
Y=({y+34}*#Scale#)
W=((368-{margin})*#Scale#)
Hidden=({inactive}||(#Tab#<>1))
DynamicVariables=1

[Reading{number}]
Meter=String
MeterStyle=Type
StringAlign=RightCenter
FontFace=Segoe UI Semibold
FontSize=(11*#Scale#)
FontColor=#Accent#
Text=[Value{number}]
ToolTipText={tooltip}
X=(368*#Scale#)
Y=(({y+26}-(#Tab#=1 ? 10 : 0))*#Scale#)
W=(107*#Scale#)
Hidden=({inactive}||{value})
DynamicVariables=1
"""


def stage(destination, fixtures):
    resources = destination / "@Resources"
    resources.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(HERE / "AgentMeter/AgentMeter.ini", destination / "AgentMeter.ini")
    shutil.copyfile(HERE / "AgentMeter/@Resources/Machine.txt", resources / "Machine.txt")
    shutil.copyfile(HERE / "../Widgets/Assets/Square44x44Logo.png", resources / "AgentMeter.png")
    shutil.copytree(fixtures / "Marks", resources / "Marks")
    for filename, sections in (("Fields", fields), ("Colors", colors), ("Rows", rows)):
        (resources / (filename + ".inc")).write_text("\n".join(sections()), encoding="ascii")


if __name__ == "__main__":
    stage(Path(sys.argv[1]), Path(sys.argv[2]))
