package hscript.utils;

import hscript.Expr;

/**
 * What makes an error easy to read: the line it is about and a name that was maybe meant.
 * The idea is from hxScript (https://github.com/MeguminBOT/hxscript).
**/
class ErrorTools {
	static inline final WIDTH:Int = 100;

	/** Counts the lines up to a character. **/
	public static function lineAt(source:String, pos:Int):Int {
		var line = 1, i = source.indexOf("\n");
		while (i != -1 && i < pos) {
			line++;
			i = source.indexOf("\n", i + 1);
		}
		return line;
	}

	/** The line of a character, with a `^` under it. **/
	public static function quote(source:String, pos:Int, caret:Bool):String {
		if (pos < 0 || pos > source.length)
			return "";
		var start = pos == 0 ? 0 : source.lastIndexOf("\n", pos - 1) + 1;
		var end = source.indexOf("\n", pos);
		if (end == -1)
			end = source.length;
		while (start < end && StringTools.isSpace(source, start)) start++;
		while (end > start && StringTools.isSpace(source, end - 1)) end--;
		if (start == end)
			return "";

		var before = "", after = "";
		if (pos < start)
			pos = start;
		if (pos > end)
			pos = end;
		if (pos - start > WIDTH - 20) {
			start = pos - 40;
			before = "...";
		}
		if (end - start > WIDTH) {
			end = start + WIDTH;
			after = "...";
		}
		// A tab is not as wide in the line as it is in front of the ^
		final text = "\n    " + before + StringTools.replace(source.substring(start, end), "\t", " ") + after;
		return caret ? text + "\n    " + StringTools.rpad("", " ", before.length + pos - start) + "^" : text;
	}

	/** Finds the name that is the closest to one that does not exist. **/
	public static function nearest(name:String, names:Iterable<String>):Null<String> {
		var best:Null<String> = null;
		var bestCost = name.length < 3 ? 1 : name.length < 6 ? 2 : name.length < 9 ? 3 : 4;
		final lower = name.toLowerCase();
		for (other in names) {
			if (other == name || other.length - name.length >= bestCost || name.length - other.length >= bestCost)
				continue;
			final cost = other.toLowerCase() == lower ? 0 : distance(name, other);
			if (cost < bestCost || (cost == bestCost && best != null && other < best)) {
				best = other;
				bestCost = cost;
			}
		}
		return best;
	}

	/** How many letters have to be changed, added, removed or swapped with the next one. **/
	static function distance(a:String, b:String):Int {
		var older:Array<Int> = [], old = [for (j in 0...b.length + 1) j];
		for (i in 1...a.length + 1) {
			final row = [i];
			for (j in 1...b.length + 1) {
				final same = a.charCodeAt(i - 1) == b.charCodeAt(j - 1);
				var cost = old[j - 1] + (same ? 0 : 1);
				if (old[j] + 1 < cost)
					cost = old[j] + 1;
				if (row[j - 1] + 1 < cost)
					cost = row[j - 1] + 1;
				if (i > 1 && j > 1 && a.charCodeAt(i - 1) == b.charCodeAt(j - 2) && a.charCodeAt(i - 2) == b.charCodeAt(j - 1) && older[j - 2] + 1 < cost)
					cost = older[j - 2] + 1;
				row.push(cost);
			}
			older = old;
			old = row;
		}
		return old[b.length];
	}

	public static function didYouMean(name:String, names:Iterable<String>):Null<String> {
		final other = nearest(name, names);
		return other == null ? null : 'Did you mean $other?';
	}

	public static function noField(o:Dynamic, className:String, field:String):String {
		final help = didYouMean(field, fieldsOf(o));
		return 'The class $className has no field "$field"' + (help == null ? "" : '. $help');
	}

	/** The names of everything in an object, a class or a class of a script. **/
	@:access(hscript.CustomClass)
	@:access(hscript.CustomClassHandler)
	public static function fieldsOf(o:Dynamic):Array<String> {
		if (o == null)
			return [];
		if (o is CustomClass)
			return (o : CustomClass).__class__fields.concat((o : CustomClass).getSuperFields());
		if (o is CustomClassHandler)
			return (o : CustomClassHandler).__staticFields;
		if (o is Class)
			return Type.getClassFields(o);
		final cls = Type.getClass(o);
		// A getter is its own field, the name of what it gets is not always one
		return cls == null ? Reflect.fields(o) : [
			for (f in Type.getInstanceFields(cls))
				StringTools.startsWith(f, "get_") || StringTools.startsWith(f, "set_") ? f.substr(4) : f
		];
	}

	/** The import a class needs, when it is one of the program. **/
	public static function findImport(name:String):Null<String> {
		#if !hscriptNoWildcardImports
		final path = TypeListRegistry.find(name);
		if (path != null)
			return 'It needs "import $path;" at the top of the script.';
		#end
		return null;
	}
}
