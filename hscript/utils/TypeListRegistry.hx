package hscript.utils;

#if !hscriptNoWildcardImports
import haxe.ds.StringMap;
import hscript.macros.WildcardMacro;

class TypeListRegistry {
    static var list(default, null):StringMap<Array<String>>;
    public static function get(pkg:String) {
        final map = list ??= WildcardMacro.getTypes();
        return map != null ? map.get(pkg) : null;
    }

    /** Finds the whole path of a type by its name, the shortest one if there are many. **/
    public static function find(name:String):Null<String> {
        var best:Null<String> = null;
        for (pkg => names in list ??= WildcardMacro.getTypes())
            if (pkg != '' && names.contains(name) && (best == null || pkg.length + name.length + 1 < best.length))
                best = '$pkg.$name';
        return best;
    }
}
#end