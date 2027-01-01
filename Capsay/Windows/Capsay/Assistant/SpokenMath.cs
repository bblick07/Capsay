using System.Text.RegularExpressions;

namespace Capsay;

/// "1 over x" -> \frac{1}{x}: turns a spoken formula into the LaTeX Desmos takes when pasted.
/// Anything it doesn't fully understand is refused, so words are never graphed as letters.
static class SpokenMath
{
    /// The formula in "graph ... (in Desmos)" and the like, as LaTeX; null when the words aren't that.
    public static string? Request(string utterance, bool onDesmos = false, string? last = null)
    {
        var text = Regex.Replace(utterance.Trim(), @"[.!?]+$", "");
        text = Regex.Replace(text, @"(?i)^(?:(?:ok|okay|now|please|hey|and|can you|could you)[,]?\s+)+", "");
        text = Regex.Replace(text, @"(?i),?\s+please$", "");
        text = Regex.Replace(text, @"(?i)^(?:open|go to|pull up)\s+desmos\s+(?:and\s+(?:then\s+)?|then\s+)", "");
        // Speech recognition writes "Desmos" as "dismos", "Des Moines" and the like.
        text = Regex.Replace(text, @"(?i)\b((?:in|on|using|into|to|open|go to|pull up)\s+)(?:d[ei][sz] ?m[aou]s{1,2}e?|des ?moines|dismiss)(?=$|\s+(?:and|then)\b)", "${1}desmos");
        text = Regex.Replace(text, @"(?i)^(?:open|go to|pull up)\s+desmos\s+(?:and\s+(?:then\s+)?|then\s+)", "");
        var named = Regex.IsMatch(text, @"(?i)\bdesmos\b");
        text = Regex.Replace(text, @"(?i)\s+(?:in|on|using|into|to)\s+desmos$", "");
        var verbs = named || onDesmos ? "graph|plot|type(?: in)?|enter|put(?: in)?|add" : "graph|plot";
        var lead = Regex.Match(text, $@"(?i)^(?:{verbs})[,:]?\s+");
        if (!lead.Success) return null;
        var formula = Regex.Replace(text[lead.Length..], @"(?i)^(?:(?:the|a|an)\s+)?(?:(?:function|equation|graph|line|curve)\s+(?:of\s+)?)?", "");
        if (last != null && Regex.IsMatch(formula, @"(?i)^(?:(?:its|the|it's|that's)\s+)?derivative$")) return Latex("derivative of that", last);
        return Latex(formula, last);
    }

    /// The numbers in a formula, or in a sentence with one: "3x squared" has 3 and 2.
    public static HashSet<string> Numbers(string text)
    {
        var s = " " + text.ToLowerInvariant() + " ";
        foreach (var (pattern, symbol) in Words) s = Regex.Replace(s, pattern, symbol);
        return [.. Regex.Matches(s, @"\d+(?:\.\d+)?").Select(m => m.Value)];
    }

    /// A formula as the model writes it: "y = x^2 + 3x + 6", "derivative of y = x^2", "f(x) = sin(x)", or LaTeX.
    public static string? Written(string formula, string? last = null)
    {
        var s = formula.Trim(' ', '$', '.', '\n').Replace("**", "^");
        foreach (var (pattern, with) in new[]
        {
            (@"\\left|\\right|\\[,;! ]", ""), (@"\\cdot|\\times", "*"), (@"\\(sin|cos|tan|ln|log|sqrt|pi)\b", " $1 "),
            (@"(?i)\\frac\s*\{\s*d\s*\}\s*\{\s*dx\s*\}|\bd\s*/\s*dx\b", "derivative of "), (@"\\frac\s*\{([^{}]*)\}\s*\{([^{}]*)\}", "(($1)/($2))"),
            (@"\^\s*\{\s*(-?\w+)\s*\}", "^$1"), (@"[{\[]", "("), (@"[}\]]", ")"),
            (@"(?i)^\s*(?:[fgh]\s*['’]?\s*\(\s*x\s*\)|y\s*['’])\s*=", "y="),
            (@"(?i)(derivative of\s*\(?\s*)(?:y|[fgh]\s*\(\s*x\s*\))\s*=", "$1"),
        }) s = Regex.Replace(s, pattern, with);
        return Latex(s, last);
    }

    /// The LaTeX as a person would write it, for the chat: \left|x^{3}\right| is |x³|.
    /// Whether one formula in x is the derivative of another, tried at a few points: 4x+3 is that of 2x^2+3x+4.
    public static bool IsDerivative(string g, string f)
    {
        var compared = 0;
        foreach (var x in new[] { -2.3, -1.1, -0.4, 0.37, 0.9, 1.7, 2.6 })
        {
            if (Value(f, x - 1e-4) is not { } a || Value(f, x + 1e-4) is not { } b || Value(g, x) is not { } slope) continue;
            if (!(Math.Abs((b - a) / 2e-4 - slope) <= 1e-3 * Math.Max(1, Math.Abs(slope)))) return false;
            compared++;
        }
        return compared >= 3;
    }

    /// A formula in x worked out at one point; null when it isn't one, or has no value there.
    public static double? Value(string latex, double x)
    {
        var s = Plain(latex).ToLowerInvariant().Replace("y=", "").Replace(" ", "");
        var i = 0;
        bool Eat(char c) { if (i < s.Length && s[i] == c) { i++; return true; } return false; }
        bool At(string w) => string.CompareOrdinal(s, i, w, 0, w.Length) == 0;
        double? Sum()
        {
            var v = Product();
            while (v != null) if (Eat('+')) v += Product(); else if (Eat('-')) v -= Product(); else break;
            return v;
        }
        double? Product()
        {
            var v = Signed();
            while (v != null && i < s.Length)
                if (Eat('*')) v *= Signed(); else if (Eat('/')) v /= Signed();
                else if (char.IsLetterOrDigit(s[i]) || s[i] == '(') v *= Power(); else break;
            return v;
        }
        double? Signed() => Eat('-') ? -Signed() : Power();
        double? Power()
        {
            if (Atom() is not { } b) return null;
            return !Eat('^') ? b : Signed() is { } n ? Math.Pow(b, n) : null;
        }
        double? Atom()
        {
            if (Eat('(')) { var v = Sum(); return Eat(')') ? v : null; }
            var start = i;
            while (i < s.Length && (char.IsAsciiDigit(s[i]) || s[i] == '.')) i++;
            if (i > start) return double.TryParse(s[start..i], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var n) ? n : null;
            foreach (var (name, f) in new (string, Func<double, double>)[] { ("sqrt", Math.Sqrt), ("sin", Math.Sin), ("cos", Math.Cos), ("tan", Math.Tan), ("abs", Math.Abs), ("ln", Math.Log), ("log", Math.Log10) })
                if (At(name)) { i += name.Length; return (i < s.Length && s[i] == '(' ? Atom() : Power()) is { } v ? f(v) : null; }
            if (At("pi")) { i += 2; return Math.PI; }
            return Eat('x') ? x : Eat('e') ? Math.E : null;
        }
        return Sum() is { } all && i == s.Length && double.IsFinite(all) ? all : null;
    }

    /// LaTeX as the model writes formulas: x^{2} is x^2.
    public static string Plain(string latex)
    {
        var s = latex;
        foreach (var (from, to) in new[] { (@"\left|", "abs("), (@"\right|", ")"), (@"\left", ""), (@"\right", ""), (@"\cdot ", "*"), (@"\pi ", "pi"), (@"\theta ", "theta"), (@"\le ", "<="), (@"\ge ", ">=") }) s = s.Replace(from, to);
        for (var was = ""; was != s;)
        {
            was = s;
            s = System.Text.RegularExpressions.Regex.Replace(s, @"\\frac\{([^{}]*)\}\{([^{}]*)\}", "($1)/($2)");
            s = System.Text.RegularExpressions.Regex.Replace(s, @"\^\{([^{}])\}", "^$1");
            s = System.Text.RegularExpressions.Regex.Replace(s, @"\^\{([^{}]*)\}", "^($1)");
            s = System.Text.RegularExpressions.Regex.Replace(s, @"\\sqrt\{([^{}]*)\}", "sqrt($1)");
        }
        return s.Replace(@"\", "");
    }

    public static string Readable(string latex)
    {
        latex = Regex.Replace(latex, @"\\int_\{(\d)\}\^\{x\}(.*)dt", "∫$2 dt from $1 to x");
        var s = latex.Replace("\\left", "").Replace("\\right", "").Replace("\\cdot ", "·").Replace("\\pi ", "π").Replace("\\theta ", "θ").Replace("\\le ", "≤").Replace("\\ge ", "≥").Replace("\\frac{d}{dx}", "d/dx ");
        s = Regex.Replace(s, @"\\(sin|cos|tan|ln|log)", "$1");
        static string Group(string part) => Regex.IsMatch(part, @"^[\p{L}\p{N}.√]+$") ? part : $"({part})";
        const string digits = "0123456789-", raised = "⁰¹²³⁴⁵⁶⁷⁸⁹⁻";
        // Innermost first, until no braces are left to open.
        var pattern = new Regex(@"\^\{([^{}]*)\}|\\sqrt\{([^{}]*)\}|\\frac\{([^{}]*)\}\{([^{}]*)\}");
        while (pattern.IsMatch(s))
            s = pattern.Replace(s, m =>
            {
                if (m.Groups[1].Success)
                    return m.Groups[1].Value.All(digits.Contains) ? new string(m.Groups[1].Value.Select(c => raised[digits.IndexOf(c)]).ToArray()) : "^" + Group(m.Groups[1].Value);
                if (m.Groups[2].Success) return "√" + Group(m.Groups[2].Value);
                return Group(m.Groups[3].Value) + "/" + Group(m.Groups[4].Value);
            }, 1);
        return s;
    }

    static readonly (string Pattern, string Symbol)[] Words =
    [
        (@"\b(?:is )?(?:greater|more) than or equal(?:s)?(?: to)?\b|\bis at least\b|>=|≥|\\geq?\b", " ≥ "), (@"\b(?:is )?less than or equal(?:s)?(?: to)?\b|\bis at most\b|<=|≤|\\leq?\b", " ≤ "),
        (@"\bis (?:greater|more) than\b", " > "), (@"\bis less than\b", " < "), (@"\\?\btheta\b|θ", " θ "),
        (@"\bthe (?=absolute|square root|sine|cosine|tangent|natural|log|derivative|integral|antiderivative|original|first)", ""), // "y equals the square root of x"
        (@"\b(?:raised )?to the power(?: of)?\b", " ^ "), (@"\b(?:raised )?to the\b", " ^ "), (@"\bpower\b", " "),
        (@"\bsquare root(?: of)?\b", " sqrt "), ("√", " sqrt "), (@"\bdivided by\b|\bover\b|÷", " / "),
        (@"\bmultiplied by\b|\btimes\b|×|·", " * "), (@"\bplus\b", " + "), (@"\bminus\b|\bnegative\b|−", " - "),
        (@"\b(?:is )?equals?(?: to)?\b", " = "), (@"\bsquared\b|²", " ^ 2 "), (@"\bcubed\b|³", " ^ 3 "),
        (@"\bopen (?:parenthesis|parentheses|paren|bracket)\b", " ( "), (@"\bclosed? (?:parenthesis|parentheses|paren|bracket)\b", " ) "),
        (@"\bsine(?: of)?\b|\bsin of\b", " sin "), (@"\bcosine(?: of)?\b|\bcos of\b", " cos "), (@"\btangent(?: of)?\b|\btan of\b", " tan "),
        (@"\bnatural log(?:arithm)?(?: of)?\b", " ln "), (@"\blog(?:arithm)?(?: of)?\b", " log "), (@"\babsolute value(?: of)?\b", " abs "), (@"\bderivative(?: of)?\b", " deriv "),
        (@"\b(?:(?:indefinite )?integral|anti-?derivative)(?: of)?\b", " integ "), (@"\bd ?x\b", " "),
        (@"\bwhy\b", " y "), (@"\bex\b", " x "), (@"\bpie\b|π", " pi "),
        (@"\bzero\b", "0"), (@"\bone\b", "1"), (@"\btwo\b", "2"), (@"\bthree\b", "3"), (@"\b(?:four|fourth)\b", "4"), (@"\b(?:five|fifth)\b", "5"),
        (@"\bsix(?:th)?\b", "6"), (@"\bseven(?:th)?\b", "7"), (@"\beight(?:h)?\b", "8"), (@"\b(?:nine|ninth)\b", "9"), (@"\bten(?:th)?\b", "10"),
    ];

    /// `last` is what "that" or "it" stands for: the formula graphed before.
    public static string? Latex(string spoken, string? last = null)
    {
        var s = " " + spoken.ToLowerInvariant().Replace("’", "'") + " ";
        s = Regex.Replace(s, @"\|([^|]+)\|", " abs ($1) ");
        foreach (var (pattern, symbol) in Words) s = Regex.Replace(s, pattern, symbol);
        var earlier = last == null ? null : Regex.Replace(last, "^y=", "");
        if (earlier != null)
        {
            // "the original function" is what a derivative or integral was taken of.
            s = Regex.Replace(s, @"\boriginal(?: (?:function|equation|one|graph))?\b|\bfirst (?:function|equation|one|graph)\b", " ¶ ");
            s = Regex.Replace(s, @"\b(?:that|it|this)(?: (?:function|equation|graph))?\b", " § ");
        }
        var tokens = new List<string>();
        foreach (Match m in Regex.Matches(s, @"\d+(?:\.\d+)?|[a-z]+|[-+*/^=()]|\S"))
        {
            var t = m.Value;
            if (char.IsDigit(t[0]) || "-+*/^=()§¶<>≤≥θ".Contains(t) || Functions.Contains(t) || t == "pi") tokens.Add(t);
            // "xy" is x times y; any other word means this isn't a formula.
            else if (t.All(Letters.Contains) && (t.Length == 1 || t.All(c => c is 'x' or 'y'))) tokens.AddRange(t.Select(c => c.ToString()));
            else return null;
        }
        if (tokens.Count == 0) return null;
        var parser = new Parser(tokens, earlier);
        var result = parser.Equation();
        // A lone number or letter is more likely a misheard word than something to graph.
        return result != null && parser.Done && result.Length > 1 ? result : null;
    }

    static readonly HashSet<string> Functions = ["sin", "cos", "tan", "ln", "log", "sqrt", "abs", "deriv", "integ"];
    const string Letters = "xyabcmntre";

    sealed class Parser(List<string> tokens, string? earlier)
    {
        int i;
        public bool Done => i == tokens.Count;
        string? Next => i < tokens.Count ? tokens[i] : null;
        bool Take(string token)
        {
            if (Next != token) return false;
            i++;
            return true;
        }

        /// Renames the variable, leaving commands such as \left and \sqrt alone.
        static string Renamed(string latex, string from, string to) =>
            Regex.Replace(latex, @"(\\[a-z]+)|" + from, m => m.Groups[1].Success ? m.Value : to);

        static string Original(string latex)
        {
            if (latex.StartsWith("\\frac{d}{dx}\\left(") && latex.EndsWith("\\right)")) return latex[18..^7];
            var body = latex.IndexOf("^{x}", StringComparison.Ordinal);
            if (latex.StartsWith("\\int_{") && latex.EndsWith("dt") && body >= 0) return Renamed(latex[(body + 4)..^2], "t", "x");
            return latex;
        }

        public string? Equation()
        {
            var left = Expression();
            var sign = Next switch { "=" or "<" or ">" => Next, "≤" => "\\le ", "≥" => "\\ge ", _ => null };
            if (left == null || sign == null) return left;
            i++;
            var right = Expression();
            return right == null ? null : left + sign + right;
        }

        string? Expression()
        {
            var sign = Take("-") ? "-" : "";
            if (Term() is not { } first) return null;
            var output = sign + first;
            while (Next is "+" or "-")
            {
                var op = tokens[i++];
                if (Term() is not { } term) return null;
                output += op + term;
            }
            return output;
        }

        string? Term()
        {
            if (Factor() is not { } output) return null;
            while (Next is { } t)
            {
                if (t == "/")
                {
                    i++;
                    if (Factor() is not { } below) return null;
                    output = $"\\frac{{{output}}}{{{below}}}";
                }
                else if (t == "*")
                {
                    i++;
                    if (Factor() is not { } f) return null;
                    output += "\\cdot " + f;
                }
                else if (t == "(" || t == "§" || t == "¶" || t == "pi" || Functions.Contains(t) || char.IsLetter(t[0]))
                {
                    if (Factor() is not { } f) return null;
                    output += f;
                }
                else break;
            }
            return output;
        }

        string? Factor()
        {
            if (Primary() is not { } output) return null;
            while (Take("^"))
            {
                var sign = Take("-") ? "-" : "";
                if (Primary() is not { } power) return null;
                output += $"^{{{sign}{power}}}";
            }
            return output;
        }

        string? Primary()
        {
            if (Next is not { } t) return null;
            i++;
            if (char.IsDigit(t[0])) return t;
            if (t == "pi") return "\\pi ";
            if (t == "θ") return "\\theta ";
            if (t == "§") return earlier == null ? null : $"\\left({earlier}\\right)";
            if (t == "¶") return earlier == null ? null : $"\\left({Original(earlier)}\\right)";
            if (t == "(")
            {
                var inside = Expression();
                return inside != null && Take(")") ? $"\\left({inside}\\right)" : null;
            }
            if (Functions.Contains(t))
            {
                // A derivative or integral is of everything that follows: "of 1 over x" is of 1/x.
                if ((t is "deriv" or "integ" ? Expression() : Factor()) is not { } argument) return null;
                if (argument.StartsWith("\\left(") && argument.EndsWith("\\right)")) argument = argument[6..^7];
                if (t == "deriv") return $"\\frac{{d}}{{dx}}\\left({argument}\\right)";
                if (t == "integ")
                {
                    // From 0, except where that diverges (1/x, ln x): then from 1.
                    var from = Regex.IsMatch(argument, @"\\frac\{[^{}]*\}\{[^{}]*x|\\ln|\\log|\^\{-") ? 1 : 0;
                    return $"\\int_{{{from}}}^{{x}}{Renamed(argument, "x", "t")}dt";
                }
                if (t == "sqrt") return $"\\sqrt{{{argument}}}";
                if (t == "abs") return $"\\left|{argument}\\right|";
                return $"\\{t}\\left({argument}\\right)";
            }
            return char.IsLetter(t[0]) ? t : null;
        }
    }
}
