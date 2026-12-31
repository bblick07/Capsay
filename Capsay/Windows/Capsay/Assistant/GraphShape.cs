using System.Globalization;
using System.Text.Json.Nodes;

namespace Capsay;

/// A shape the model named and placed, as the equation for it. Writing the equation itself, the model
/// dropped a square and drew a parabola for a circle.
static class GraphShape
{
    static double? N(JsonNode? v) => v is JsonValue j && double.TryParse(j.ToJsonString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var d) && Math.Abs(d) < 1e9 ? d : null;
    static (double X, double Y)? Point(JsonNode? v) => v is JsonArray { Count: 2 } a && N(a[0]) is { } x && N(a[1]) is { } y ? (x, y) : null;
    static string Text(double v) => (Math.Round(v, 6) + 0.0).ToString("0.######", CultureInfo.InvariantCulture);
    static string From(string letter, double v) => v == 0 ? letter : $"({letter}{(v < 0 ? "+" : "-")}{Text(Math.Abs(v))})";
    static string Plus(double v) => v == 0 ? "" : (v < 0 ? "-" : "+") + Text(Math.Abs(v));
    static string Line(double m, (double X, double Y) p)
    {
        var b = p.Y - m * p.X;
        return m == 0 ? "y=" + Text(b) : $"y={(m == 1 ? "" : m == -1 ? "-" : Text(m))}x{Plus(b)}";
    }

    public static string? Equation(JsonObject item)
    {
        var at = Point(item["at"]);
        switch (TaskAgent.Str(item, "a"))
        {
            case "circle":
                return at is { } c && N(item["radius"]) is > 0 and var r ? $"{From("x", c.X)}^2+{From("y", c.Y)}^2={Text(r * r)}" : null;
            case "ellipse":
                return at is { } e && N(item["width"]) is > 0 and var w && N(item["height"]) is > 0 and var h
                    ? $"{From("x", e.X)}^2/{Text(w * w / 4)}+{From("y", e.Y)}^2/{Text(h * h / 4)}=1" : null;
            case "parabola":
                if (at is not { } v) return null;
                return TaskAgent.Str(item, "opens") switch
                {
                    "up" => $"y={From("x", v.X)}^2{Plus(v.Y)}",
                    "down" => $"y=-{From("x", v.X)}^2{Plus(v.Y)}",
                    "right" => $"x={From("y", v.Y)}^2{Plus(v.X)}",
                    "left" => $"x=-{From("y", v.Y)}^2{Plus(v.X)}",
                    _ => null,
                };
            case "line":
                if (Point(item["point"]) is { } p && N(item["slope"]) is { } m) return Line(m, p);
                if (item["points"] is not JsonArray { Count: 2 } ends || Point(ends[0]) is not { } a || Point(ends[1]) is not { } b || a == b) return null;
                return a.X == b.X ? "x=" + Text(a.X) : Line((b.Y - a.Y) / (b.X - a.X), a);
            case "vertical line": return N(item["x"]) is { } x ? "x=" + Text(x) : null;
            case "horizontal line": return N(item["y"]) is { } y ? "y=" + Text(y) : null;
            case "heart": return "(x^2+y^2-1)^3=x^2*y^3";
            default: return TaskAgent.Str(item, "formula");
        }
    }

    /// How each is written, for the model.
    public const string Lines = """
        {"a":"circle","at":[X,Y],"radius":R}  at is its center; the radius is half of what it measures across
        {"a":"ellipse","at":[X,Y],"height":H,"width":W}  its full height and width
        {"a":"parabola","at":[X,Y],"opens":"up"}  at is its vertex; opens up, down, right or left. A sideways one opens right
        {"a":"line","points":[[X1,Y1],[X2,Y2]]}  through two points
        {"a":"line","point":[X,Y],"slope":M}  a y intercept is the point [0,Y]
        {"a":"vertical line","x":X}
        {"a":"horizontal line","y":Y}
        {"a":"heart"}
        {"formula":"y=..."}  anything else, or when the user gave the equation
        """;

    /// The keys are filled in the order they are given here, so the shape is named before its numbers.
    public static JsonObject Format()
    {
        static JsonObject Number() => new() { ["type"] = "number" };
        static JsonObject Pair() => new() { ["type"] = "array", ["items"] = Number(), ["minItems"] = 2, ["maxItems"] = 2 };
        static JsonObject Shape(string? name, params (string Key, JsonObject Kind)[] fields)
        {
            var properties = new JsonObject();
            if (name != null) properties["a"] = new JsonObject { ["type"] = "string", ["enum"] = new JsonArray(name) };
            foreach (var (key, kind) in fields) properties[key] = kind;
            var required = new JsonArray([.. properties.Select(p => (JsonNode)p.Key)]);
            return new() { ["type"] = "object", ["properties"] = properties, ["required"] = required };
        }
        return new()
        {
            ["anyOf"] = new JsonArray(
                Shape("circle", ("at", Pair()), ("radius", Number())),
                Shape("ellipse", ("at", Pair()), ("height", Number()), ("width", Number())),
                Shape("parabola", ("at", Pair()), ("opens", new() { ["type"] = "string", ["enum"] = new JsonArray("up", "down", "left", "right") })),
                Shape("line", ("points", new() { ["type"] = "array", ["items"] = Pair(), ["minItems"] = 2, ["maxItems"] = 2 })),
                Shape("line", ("point", Pair()), ("slope", Number())),
                Shape("vertical line", ("x", Number())),
                Shape("horizontal line", ("y", Number())),
                Shape("heart"),
                Shape(null, ("formula", new() { ["type"] = "string" }))),
        };
    }
}
