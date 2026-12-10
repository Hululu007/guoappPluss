package com.jiaguoliang.candy.runtime.js;

import com.jiaguoliang.candy.runtime.api.SpiderRuntimeException;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * catvod JS 爬虫源码变换：把 ESM 形态 + 现代语法降级成 Rhino 1.7.15
 * 能跑的代码。变换是文本级（正则 + 括号匹配扫描），不是真 AST，
 * 局限写在各步骤注释里；思路参考 Go 核心的 import/export 变换，
 * 但 Rhino 不支持 class/async/?. /??，这里多做三层语法降级。
 *
 * 变换顺序：
 *  1. import：catvod 具名/命名空间/默认绑定到注入的 __catvod；
 *     assets:// 绑定到 CryptoJS 全局；副作用 import 去掉；
 *     其余外部 import 报错（多文件爬虫不支持）。
 *  2. export：default 改赋值 __catvodExports.default；具名导出去
 *     export；export {x as default} 改赋值、其余导出列表去掉；
 *     无默认导出但有 __jsEvalReturn 的旧式爬虫补默认赋值。
 *  3. async/await 降级：去掉 async/await 关键字。注入的 req 是同步
 *     阻塞的，线性代码（await req(...)、await this.fetch(...)）去掉
 *     await 直接拿到结果。局限：真正依赖异步时序的代码（Promise
 *     链的 .then 回调里继续 await、并发竞速、await 非同步原语的
 *     Promise）语义会变；Promise.all 已在 shim 里做同步降级兜底，
 *     入口返回真 Promise 时引擎 pump 微任务/定时器等待落定。
 *  4. ?. / ?? 降级为 . / ||（Rhino 1.7.15 无此语法，1.8 才有）：
 *     空安全语义丢失，a?.b 在 a 为 null 时会抛错而非返回 undefined。
 *  5. class 降级为构造函数 + prototype（Rhino 全版本无 class 语法）：
 *     支持 extends、constructor/super(...)、实例/静态方法、get/set、
 *     生成器方法、实例/静态字段（含箭头函数字段）、计算方法名、
 *     #私有字段改名 _字段。局限：super 属性的 getter this 绑定、
 *     类声明提升语义（var 提升为 undefined 而非 TDZ）、静态块、
 *     私有方法真封装——社区爬虫基本不用，碰到会语法报错而非静默错。
 *
 * 文本变换的共同局限：字符串/注释/正则字面量里出现 async、await、
 * ?.、?? 等字样可能被误改（class 扫描会跳过字符串与注释，相对安全）。
 */
final class JsTransform {

    private JsTransform() {
    }

    private static final String ID = "[A-Za-z_$][\\w$]*";

    private static final Pattern ASSETS_IMPORT = Pattern.compile(
            "(?m)^[ \\t]*import\\s+(?:\\{([^}]*)\\}|\\*\\s+as\\s+(" + ID
                    + ")|(" + ID + "))\\s+from\\s+[\"']assets://[^\"']*[\"'];?[ \\t]*$");
    private static final Pattern SIDE_IMPORT = Pattern.compile(
            "(?m)^[ \\t]*import\\s+[\"'][^\"']+[\"'];?[ \\t]*$");
    private static final Pattern CATVOD_IMPORT = Pattern.compile(
            "(?m)^[ \\t]*import\\s+(?:\\{([^}]*)\\}|\\*\\s+as\\s+(" + ID
                    + ")|(" + ID + "))\\s+from\\s+[\"']catvod[\"'];?[ \\t]*$");
    private static final Pattern ANY_IMPORT = Pattern.compile(
            "(?m)^[ \\t]*import\\s+.*\\sfrom\\s+[\"'][^\"']+[\"']");
    private static final Pattern EXPORT_LIST = Pattern.compile(
            "(?m)^[ \\t]*export\\s*\\{([^}]*)\\};?[ \\t]*$");
    private static final Pattern EXPORT_DEFAULT = Pattern.compile(
            "(?m)^([ \\t]*)export\\s+default\\s+");
    private static final Pattern EXPORT_NAMED = Pattern.compile(
            "(?m)^([ \\t]*)export\\s+((?:async\\s+)?(?:class|function|const|let|var)\\s)");

    /** 变换爬虫源码；多文件 import 抛 spider_dependency。 */
    static String transform(String code) throws SpiderRuntimeException {
        String out = code;
        // assets:// 内置库（crypto-js 等）：shim 已提供等价全局 CryptoJS，
        // 具名/默认/命名空间 import 一律绑到该全局。
        out = replaceAll(out, ASSETS_IMPORT, matcher -> {
            String named = matcher.group(1);
            if (named != null) {
                StringBuilder sb = new StringBuilder();
                for (String[] pair : importNames(named)) {
                    sb.append("var ").append(pair[1])
                            .append(" = CryptoJS;\n");
                }
                return sb.toString();
            }
            String name = matcher.group(2) != null
                    ? matcher.group(2) : matcher.group(3);
            return "var " + name + " = CryptoJS;";
        });
        out = SIDE_IMPORT.matcher(out).replaceAll("");
        out = replaceAll(out, CATVOD_IMPORT, matcher -> {
            String named = matcher.group(1);
            if (named != null) {
                List<String> parts = new ArrayList<>();
                for (String[] pair : importNames(named)) {
                    parts.add(pair[0].equals(pair[1])
                            ? pair[0] : pair[0] + ": " + pair[1]);
                }
                StringBuilder joined = new StringBuilder();
                for (String part : parts) {
                    if (joined.length() > 0) joined.append(", ");
                    joined.append(part);
                }
                return "var {" + joined + "} = __catvod;";
            }
            if (matcher.group(2) != null) {
                return "var " + matcher.group(2) + " = __catvod;";
            }
            return "var " + matcher.group(3) + " = __catvod.Spider;";
        });
        if (ANY_IMPORT.matcher(out).find()) {
            throw new SpiderRuntimeException("spider_dependency",
                    "该 JS 爬虫引用了外部文件，暂不支持多文件爬虫");
        }
        out = replaceAll(out, EXPORT_LIST, matcher -> {
            StringBuilder sb = new StringBuilder();
            for (String[] pair : importNames(matcher.group(1))) {
                if (pair[1].equals("default")) {
                    sb.append("__catvodExports.default = ")
                            .append(pair[0]).append(";\n");
                }
            }
            return sb.toString();
        });
        boolean hasDefault = EXPORT_DEFAULT.matcher(out).find()
                || out.contains("__catvodExports.default");
        out = EXPORT_DEFAULT.matcher(out)
                .replaceAll("$1__catvodExports.default = ");
        if (!hasDefault && out.contains("__jsEvalReturn")) {
            // 旧式爬虫：export function __jsEvalReturn() 返回五入口对象。
            out += "\n__catvodExports.default = __jsEvalReturn;\n";
        }
        out = EXPORT_NAMED.matcher(out).replaceAll("$1$2");
        out = downgradeAsync(out);
        out = downgradeOptionalChain(out);
        out = downgradePrivateNames(out);
        out = downgradeClasses(out);
        return out;
    }

    /** 是否带默认导出入口（validate 查入口用，变换后判断）。 */
    static boolean hasEntry(String transformed) {
        return transformed.contains("__catvodExports.default");
    }

    /** import/export 名字列表 -> [原名, 别名] 对。 */
    private static List<String[]> importNames(String list) {
        List<String[]> pairs = new ArrayList<>();
        for (String item : list.split(",")) {
            String name = item.trim();
            if (name.isEmpty()) continue;
            String[] alias = name.split("\\s+as\\s+");
            if (alias.length == 2) {
                pairs.add(new String[]{alias[0].trim(), alias[1].trim()});
            } else {
                pairs.add(new String[]{name, name});
            }
        }
        return pairs;
    }

    private interface Replacement {
        String apply(Matcher matcher);
    }

    private static String replaceAll(String code, Pattern pattern,
                                     Replacement replacement) {
        Matcher matcher = pattern.matcher(code);
        StringBuffer sb = new StringBuffer();
        while (matcher.find()) {
            matcher.appendReplacement(sb,
                    Matcher.quoteReplacement(replacement.apply(matcher)));
        }
        matcher.appendTail(sb);
        return sb.toString();
    }

    // ---- async/await 降级 ----

    private static String downgradeAsync(String code) {
        String out = code;
        boolean asyncGenerator = Pattern.compile("\\basync\\s*\\*").matcher(out).find();
        // async function / async *gen / async 箭头 / async 方法。
        out = out.replaceAll("\\basync\\s+function\\b", "function");
        out = out.replaceAll("\\basync\\s*\\*\\s*", "*");
        out = out.replaceAll("\\basync\\s*(\\([^()]*\\)|" + ID + ")\\s*=>", "$1 =>");
        out = out.replaceAll("(?m)^([ \\t]*)async\\s+(?=" + ID + "\\s*\\()", "$1");
        out = out.replaceAll("([{,;]\\s*)async\\s+(?=" + ID + "\\s*\\()", "$1");
        out = out.replaceAll("\\bstatic\\s+async\\s+", "static ");
        // await 表达式：去掉关键字，同步原语直接给结果。
        out = out.replaceAll("(?<![\\w$.])await\\s+", "");
        out = out.replaceAll("(?<![\\w$.])await(?=\\()", "");
        if (asyncGenerator) {
            // async generator 已降为普通 generator，yield 改直通取值；
            // 真 generator（function* + .next()）不在此列，不动 yield。
            out = out.replaceAll("(?<![\\w$.])yield\\s+", "");
            out = out.replaceAll("(?<![\\w$.])yield\\s*;", ";");
        }
        return out;
    }

    // ---- ?. / ?? 降级 ----

    private static String downgradeOptionalChain(String code) {
        String out = code;
        out = out.replaceAll("\\?\\.\\[", "[");
        out = out.replaceAll("\\?\\.\\(", "(");
        out = out.replaceAll("\\?\\.(?=[A-Za-z_$])", ".");
        // ??= 不在此列（逻辑赋值 Rhino 也不支持，碰到语法报错）。
        out = out.replaceAll("\\?\\?(?!=)", "||");
        return out;
    }

    // ---- #私有字段/方法改名 ----

    private static String downgradePrivateNames(String code) {
        String out = code;
        out = out.replaceAll("\\bthis\\.#", "this._");
        out = out.replaceAll("(?m)^([ \\t]*)#(?=[A-Za-z_$])", "$1_");
        out = out.replaceAll("\\bstatic\\s+#", "static _");
        return out;
    }

    // ---- class 降级 ----

    /**
     * 逐个找 class 关键字（跳过字符串/注释/模板/正则字面量），
     * 解析类名、extends、类体，改写为 IIFE 构造函数后继续扫描
     * 改写点之后（类体内的嵌套 class 在改写前已递归处理）。
     */
    static String downgradeClasses(String code) {
        StringBuilder out = new StringBuilder(code);
        int from = 0;
        while (true) {
            int at = findClassKeyword(out, from);
            if (at < 0) break;
            ClassDecl decl = parseClass(out, at);
            if (decl == null) {
                // 解析不了（残缺语法）：跳过让 Rhino 报语法错误。
                from = at + 5;
                continue;
            }
            String replacement = renderClass(decl);
            boolean declaration = isDeclarationContext(out, at)
                    && decl.name != null;
            if (declaration) {
                replacement = "var " + decl.name + " = " + replacement + ";";
            }
            out.replace(at, decl.end, replacement);
            from = at + replacement.length();
        }
        return out.toString();
    }

    private static final class ClassDecl {
        String name;
        String superExpr;
        String body;
        int end;
    }

    private static ClassDecl parseClass(CharSequence code, int at) {
        int i = skipSpaceAndComments(code, at + 5);
        ClassDecl decl = new ClassDecl();
        String word = readIdentifier(code, i);
        if (word != null && !word.equals("extends")) {
            decl.name = word;
            i = skipSpaceAndComments(code, i + word.length());
            word = readIdentifier(code, i);
        }
        if ("extends".equals(word)) {
            i = skipSpaceAndComments(code, i + word.length());
            int brace = findClassBodyBrace(code, i);
            if (brace < 0) return null;
            decl.superExpr = code.subSequence(i, brace).toString().trim();
            i = brace;
        }
        if (i >= code.length() || code.charAt(i) != '{') return null;
        int close = findMatching(code, i, '{', '}');
        if (close < 0) return null;
        decl.body = code.subSequence(i + 1, close).toString();
        decl.end = close + 1;
        return decl;
    }

    /** extends 表达式结束处：深度 0 的 {（跳过括号与字符串）。 */
    private static int findClassBodyBrace(CharSequence code, int from) {
        int depth = 0;
        int i = from;
        while (i < code.length()) {
            char c = code.charAt(i);
            int skipped = skipLiteral(code, i);
            if (skipped > i) {
                i = skipped;
                continue;
            }
            if (c == '(' || c == '[') depth++;
            else if (c == ')' || c == ']') depth--;
            else if (c == '{' && depth == 0) return i;
            else if (c == ';' && depth == 0) return -1;
            i++;
        }
        return -1;
    }

    /** class 前的显著字符判断声明/表达式位置。 */
    private static boolean isDeclarationContext(CharSequence code, int at) {
        int i = at - 1;
        while (i >= 0 && Character.isWhitespace(code.charAt(i))) i--;
        if (i < 0) return true;
        char c = code.charAt(i);
        if (c == ';' || c == '{' || c == '}') return true;
        if (Character.isJavaIdentifierPart(c)) {
            int start = i;
            while (start >= 0
                    && Character.isJavaIdentifierPart(code.charAt(start))) {
                start--;
            }
            String word = code.subSequence(start + 1, i + 1).toString();
            // return/case/typeof/new 后是表达式；else/do 后是声明。
            return word.equals("else") || word.equals("do");
        }
        return false;
    }

    private static final class Member {
        boolean isStatic;
        boolean isGenerator;
        String kind; // method/get/set/field
        String name; // 标识符或字符串字面量（含引号）
        String computed; // 计算名表达式（与 name 二选一）
        String params;
        String body;
        String initializer;

        String keyExpr() {
            return computed != null ? computed : name.startsWith("\"")
                    || name.startsWith("'") ? name : "\"" + name + "\"";
        }
    }

    private static String renderClass(ClassDecl decl) {
        String className = decl.name != null ? decl.name : "__CandyClass";
        List<Member> members = parseMembers(decl.body);
        Member ctor = null;
        List<Member> instanceFields = new ArrayList<>();
        List<Member> staticFields = new ArrayList<>();
        for (Member member : members) {
            if (!member.isStatic && "method".equals(member.kind)
                    && "constructor".equals(member.name)) {
                ctor = member;
            } else if ("field".equals(member.kind)) {
                (member.isStatic ? staticFields : instanceFields).add(member);
            }
        }
        StringBuilder sb = new StringBuilder();
        sb.append("(function () {\n");
        if (decl.superExpr != null) {
            sb.append("var __Super = (")
                    .append(downgradeClasses(decl.superExpr)).append(");\n");
        }
        // 构造函数：字段初始化插在 super(...) 之后（无 super 则开头）。
        String ctorParams = ctor != null ? ctor.params : "";
        String ctorBody = ctor != null
                ? transformSuper(downgradeClasses(ctor.body), decl, true, false)
                : (decl.superExpr != null
                        ? "__Super.apply(this, arguments);\n" : "");
        StringBuilder fieldInit = new StringBuilder();
        for (Member field : instanceFields) {
            fieldInit.append("this.").append(fieldAccess(field)).append(" = ")
                    .append(field.initializer != null
                            ? "(" + downgradeClasses(field.initializer) + ")"
                            : "undefined")
                    .append(";\n");
        }
        if (fieldInit.length() > 0) {
            int insertAt = superCallEnd(ctorBody);
            ctorBody = ctorBody.substring(0, insertAt) + fieldInit
                    + ctorBody.substring(insertAt);
        }
        sb.append("function ").append(className).append("(")
                .append(ctorParams).append(") {\n").append(ctorBody)
                .append("\n}\n");
        if (decl.superExpr != null) {
            sb.append(className)
                    .append(".prototype = Object.create(__Super.prototype);\n")
                    .append(className).append(".prototype.constructor = ")
                    .append(className).append(";\n")
                    .append("Object.setPrototypeOf(").append(className)
                    .append(", __Super);\n");
        }
        // 方法与 get/set：defineProperty 保持 class 的不可枚举语义。
        Map<String, Member[]> accessors = new LinkedHashMap<>();
        for (Member member : members) {
            if (member == ctor || "field".equals(member.kind)) continue;
            String target = member.isStatic ? className : className + ".prototype";
            String body = transformSuper(downgradeClasses(member.body),
                    decl, false, member.isStatic);
            if ("method".equals(member.kind)) {
                sb.append("Object.defineProperty(").append(target).append(", ")
                        .append(member.keyExpr())
                        .append(", {value: function")
                        .append(member.isGenerator ? "*" : "")
                        .append(" (").append(member.params).append(") {\n")
                        .append(body).append("\n}, writable: true,")
                        .append(" configurable: true});\n");
            } else {
                String key = (member.isStatic ? "s:" : "i:") + member.keyExpr();
                Member[] pair = accessors.computeIfAbsent(key,
                        k -> new Member[2]);
                pair["get".equals(member.kind) ? 0 : 1] = member;
            }
        }
        for (Map.Entry<String, Member[]> entry : accessors.entrySet()) {
            Member getter = entry.getValue()[0];
            Member setter = entry.getValue()[1];
            Member any = getter != null ? getter : setter;
            String target = any.isStatic ? className : className + ".prototype";
            sb.append("Object.defineProperty(").append(target).append(", ")
                    .append(any.keyExpr()).append(", {");
            if (getter != null) {
                sb.append("get: function () {\n")
                        .append(transformSuper(downgradeClasses(getter.body),
                                decl, false, getter.isStatic))
                        .append("\n}, ");
            }
            if (setter != null) {
                sb.append("set: function (").append(setter.params).append(") {\n")
                        .append(transformSuper(downgradeClasses(setter.body),
                                decl, false, setter.isStatic))
                        .append("\n}, ");
            }
            sb.append("configurable: true});\n");
        }
        for (Member field : staticFields) {
            sb.append(className).append(".").append(fieldAccess(field))
                    .append(" = ")
                    .append(field.initializer != null
                            ? "(" + downgradeClasses(field.initializer) + ")"
                            : "undefined")
                    .append(";\n");
        }
        sb.append("return ").append(className).append(";\n})()");
        return sb.toString();
    }

    private static String fieldAccess(Member field) {
        if (field.computed != null) return "[" + field.computed + "]";
        if (field.name.startsWith("\"") || field.name.startsWith("'")) {
            return "[" + field.name + "]";
        }
        return field.name;
    }

    /** super(...) 语句结束位置（字段初始化插入点），无则 0。 */
    private static int superCallEnd(String ctorBody) {
        Matcher matcher = Pattern.compile("__Super\\.call\\(this").matcher(ctorBody);
        if (!matcher.find()) return 0;
        int open = ctorBody.indexOf('(', matcher.start());
        int close = findMatching(ctorBody, open, '(', ')');
        if (close < 0) return 0;
        int end = close + 1;
        while (end < ctorBody.length()
                && Character.isWhitespace(ctorBody.charAt(end))) end++;
        if (end < ctorBody.length() && ctorBody.charAt(end) == ';') end++;
        return end;
    }

    /** super 调用/属性改写为 __Super 显式调用。 */
    private static String transformSuper(String body, ClassDecl decl,
                                         boolean inCtor, boolean isStatic) {
        if (decl.superExpr == null) return body;
        String out = body;
        String base = isStatic ? "__Super" : "__Super.prototype";
        out = out.replaceAll("\\bsuper\\.(" + ID + ")\\s*\\(\\s*\\)",
                base + ".$1.call(this)");
        out = out.replaceAll("\\bsuper\\.(" + ID + ")\\s*\\(",
                base + ".$1.call(this, ");
        out = out.replaceAll("\\bsuper\\.(" + ID + ")", base + ".$1");
        if (inCtor) {
            out = out.replaceAll("\\bsuper\\s*\\(\\s*\\)", "__Super.call(this)");
            out = out.replaceAll("\\bsuper\\s*\\(", "__Super.call(this, ");
        }
        return out;
    }

    /** 解析类体成员（深度 1）。解析不了的成员跳过，留给 Rhino 报错。 */
    private static List<Member> parseMembers(String body) {
        List<Member> members = new ArrayList<>();
        int i = 0;
        int length = body.length();
        while (i < length) {
            i = skipSpaceAndComments(body, i);
            if (i >= length) break;
            if (body.charAt(i) == ';') {
                i++;
                continue;
            }
            Member member = new Member();
            member.kind = "method";
            // static 修饰（名为 static 的方法/字段除外）。
            String word = readIdentifier(body, i);
            if ("static".equals(word)) {
                int after = skipSpaceAndComments(body, i + word.length());
                char next = after < length ? body.charAt(after) : '\0';
                if (next != '(' && next != '=' && next != ';' && next != '{') {
                    member.isStatic = true;
                    i = after;
                    word = readIdentifier(body, i);
                }
            }
            if (i < length && body.charAt(i) == '*') {
                member.isGenerator = true;
                i = skipSpaceAndComments(body, i + 1);
                word = readIdentifier(body, i);
            }
            // get/set 修饰（名为 get/set 的方法除外）。
            if ("get".equals(word) || "set".equals(word)) {
                int after = skipSpaceAndComments(body, i + word.length());
                char next = after < length ? body.charAt(after) : '\0';
                if (next != '(' && next != '=' && next != ';') {
                    member.kind = word;
                    i = after;
                    word = readIdentifier(body, i);
                    if (i < length && body.charAt(i) == '*') {
                        i = skipSpaceAndComments(body, i + 1);
                        word = readIdentifier(body, i);
                    }
                }
            }
            // 成员名：标识符 / 字符串 / 计算名。
            if (i < length && body.charAt(i) == '[') {
                int close = findMatching(body, i, '[', ']');
                if (close < 0) break;
                member.computed = body.substring(i + 1, close);
                i = close + 1;
            } else if (i < length
                    && (body.charAt(i) == '"' || body.charAt(i) == '\'')) {
                int end = skipLiteral(body, i);
                member.name = body.substring(i, end);
                i = end;
            } else if (word != null) {
                member.name = word;
                i += word.length();
            } else {
                // 无法识别的成员：跳到下一个深度 0 分号/右括号后。
                i = skipMember(body, i);
                continue;
            }
            i = skipSpaceAndComments(body, i);
            if (i < length && body.charAt(i) == '(') {
                int closeParen = findMatching(body, i, '(', ')');
                if (closeParen < 0) break;
                member.params = body.substring(i + 1, closeParen);
                i = skipSpaceAndComments(body, closeParen + 1);
                if (i >= length || body.charAt(i) != '{') break;
                int closeBrace = findMatching(body, i, '{', '}');
                if (closeBrace < 0) break;
                member.body = body.substring(i + 1, closeBrace);
                i = closeBrace + 1;
                members.add(member);
            } else {
                // 字段：可选 = 初始化式，以 ; 或成员边界结束。
                member.kind = "field";
                if (i < length && body.charAt(i) == '=') {
                    int end = fieldInitializerEnd(body, i + 1);
                    member.initializer = body.substring(i + 1, end).trim();
                    i = end;
                }
                if (i < length && body.charAt(i) == ';') i++;
                members.add(member);
            }
        }
        return members;
    }

    /**
     * 字段初始化式结束位置：深度 0 的 ; 或换行后跟新成员
     * （无分号 ASI 形态的启发式，初始化式尾随运算符时不切）。
     */
    private static int fieldInitializerEnd(String body, int from) {
        int depth = 0;
        int i = from;
        while (i < body.length()) {
            char c = body.charAt(i);
            int skipped = skipLiteral(body, i);
            if (skipped > i) {
                i = skipped;
                continue;
            }
            if (c == '(' || c == '[' || c == '{') depth++;
            else if (c == ')' || c == ']' || c == '}') {
                if (depth == 0) return i;
                depth--;
            } else if (c == ';' && depth == 0) {
                return i;
            } else if (c == '\n' && depth == 0) {
                String soFar = body.substring(from, i).trim();
                if (!soFar.isEmpty()
                        && !"+-*/%.,?:&|=<>()".contains(
                                soFar.substring(soFar.length() - 1))
                        && looksLikeMemberStart(body, i + 1)) {
                    return i;
                }
            }
            i++;
        }
        return i;
    }

    private static boolean looksLikeMemberStart(String body, int from) {
        int i = skipSpaceAndComments(body, from);
        if (i >= body.length()) return false;
        String word = readIdentifier(body, i);
        if (word == null) return body.charAt(i) == '#';
        int after = skipSpaceAndComments(body, i + word.length());
        if (after >= body.length()) return false;
        char next = body.charAt(after);
        return next == '(' || next == '=' || next == ';'
                || "static".equals(word) || "async".equals(word)
                || "get".equals(word) || "set".equals(word);
    }

    private static int skipMember(String body, int from) {
        int depth = 0;
        int i = from;
        while (i < body.length()) {
            char c = body.charAt(i);
            int skipped = skipLiteral(body, i);
            if (skipped > i) {
                i = skipped;
                continue;
            }
            if (c == '{' || c == '(' || c == '[') depth++;
            else if (c == '}' || c == ')' || c == ']') {
                depth--;
                if (depth <= 0) return i + 1;
            } else if (c == ';' && depth == 0) {
                return i + 1;
            }
            i++;
        }
        return i;
    }

    // ---- 扫描工具（跳过字符串/注释/模板/正则字面量）----

    /**
     * 若 i 处是字符串/注释/模板/正则字面量，返回其结束位置
     * （不含），否则返回 i。正则判断用前一显著字符启发式。
     */
    private static int skipLiteral(CharSequence code, int i) {
        if (i >= code.length()) return i;
        char c = code.charAt(i);
        if (c == '"' || c == '\'') {
            int j = i + 1;
            while (j < code.length()) {
                char ch = code.charAt(j);
                if (ch == '\\') j += 2;
                else if (ch == c) return j + 1;
                else if (ch == '\n') return j;
                else j++;
            }
            return j;
        }
        if (c == '`') {
            int j = i + 1;
            while (j < code.length()) {
                char ch = code.charAt(j);
                if (ch == '\\') j += 2;
                else if (ch == '`') return j + 1;
                else if (ch == '$' && j + 1 < code.length()
                        && code.charAt(j + 1) == '{') {
                    int close = findMatching(code, j + 1, '{', '}');
                    if (close < 0) return code.length();
                    j = close + 1;
                } else j++;
            }
            return j;
        }
        if (c == '/' && i + 1 < code.length()) {
            char next = code.charAt(i + 1);
            if (next == '/') {
                int j = i + 2;
                while (j < code.length() && code.charAt(j) != '\n') j++;
                return j;
            }
            if (next == '*') {
                int end = indexOf(code, "*/", i + 2);
                return end < 0 ? code.length() : end + 2;
            }
            if (regexAllowedBefore(code, i)) {
                int j = i + 1;
                boolean inClass = false;
                while (j < code.length()) {
                    char ch = code.charAt(j);
                    if (ch == '\\') j += 2;
                    else if (ch == '[') { inClass = true; j++; }
                    else if (ch == ']') { inClass = false; j++; }
                    else if (ch == '/' && !inClass) {
                        j++;
                        while (j < code.length() && Character.isLetter(
                                code.charAt(j))) j++;
                        return j;
                    } else if (ch == '\n') return i;
                    else j++;
                }
                return i;
            }
        }
        return i;
    }

    /** / 前的显著 token 是否允许正则字面量（而非除法）。 */
    private static boolean regexAllowedBefore(CharSequence code, int i) {
        int j = i - 1;
        while (j >= 0 && Character.isWhitespace(code.charAt(j))) j--;
        if (j < 0) return true;
        char c = code.charAt(j);
        if (Character.isJavaIdentifierPart(c)) {
            int start = j;
            while (start >= 0
                    && Character.isJavaIdentifierPart(code.charAt(start))) {
                start--;
            }
            String word = code.subSequence(start + 1, j + 1).toString();
            return word.equals("return") || word.equals("typeof")
                    || word.equals("case") || word.equals("in")
                    || word.equals("of") || word.equals("new")
                    || word.equals("delete") || word.equals("void")
                    || word.equals("instanceof") || word.equals("do")
                    || word.equals("else");
        }
        return "(,=:[!&|?{};+-*%<>^~".indexOf(c) >= 0;
    }

    /** 找与 open 处配对的 close（跳过字面量），找不到返回 -1。 */
    private static int findMatching(CharSequence code, int open,
                                    char openChar, char closeChar) {
        int depth = 0;
        int i = open;
        while (i < code.length()) {
            int skipped = skipLiteral(code, i);
            if (skipped > i) {
                i = skipped;
                continue;
            }
            char c = code.charAt(i);
            if (c == openChar) depth++;
            else if (c == closeChar) {
                depth--;
                if (depth == 0) return i;
            }
            i++;
        }
        return -1;
    }

    /** 找下一个 class 关键字（跳过字面量；排除 obj.class 与 {class:..}）。 */
    private static int findClassKeyword(CharSequence code, int from) {
        int i = from;
        while (i < code.length()) {
            int skipped = skipLiteral(code, i);
            if (skipped > i) {
                i = skipped;
                continue;
            }
            if (code.charAt(i) == 'c'
                    && i + 5 <= code.length()
                    && code.subSequence(i, i + 5).toString().equals("class")) {
                boolean beforeOk = i == 0
                        || (!Character.isJavaIdentifierPart(code.charAt(i - 1))
                                && code.charAt(i - 1) != '.'
                                && code.charAt(i - 1) != '$');
                boolean afterOk = i + 5 >= code.length()
                        || Character.isWhitespace(code.charAt(i + 5))
                        || code.charAt(i + 5) == '{';
                if (beforeOk && afterOk) return i;
            }
            i++;
        }
        return -1;
    }

    private static int skipSpaceAndComments(CharSequence code, int from) {
        int i = from;
        while (i < code.length()) {
            if (Character.isWhitespace(code.charAt(i))) {
                i++;
                continue;
            }
            if (code.charAt(i) == '/' && i + 1 < code.length()
                    && (code.charAt(i + 1) == '/' || code.charAt(i + 1) == '*')) {
                i = skipLiteral(code, i);
                continue;
            }
            break;
        }
        return i;
    }

    private static String readIdentifier(CharSequence code, int from) {
        if (from >= code.length()) return null;
        char first = code.charAt(from);
        if (!Character.isLetter(first) && first != '_' && first != '$') {
            return null;
        }
        int i = from + 1;
        while (i < code.length()) {
            char c = code.charAt(i);
            if (!Character.isLetterOrDigit(c) && c != '_' && c != '$') break;
            i++;
        }
        return code.subSequence(from, i).toString();
    }

    private static int indexOf(CharSequence code, String needle, int from) {
        int max = code.length() - needle.length();
        for (int i = Math.max(0, from); i <= max; i++) {
            boolean match = true;
            for (int j = 0; j < needle.length(); j++) {
                if (code.charAt(i + j) != needle.charAt(j)) {
                    match = false;
                    break;
                }
            }
            if (match) return i;
        }
        return -1;
    }
}
