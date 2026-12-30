package hscript.macros;

import haxe.macro.Context;
import haxe.macro.Expr;

class VoidMacro {
	/** Makes calls that don't return anything give `null` **/
	public static macro function valueOf(e:Expr):Expr {
		return switch(haxe.macro.TypeTools.follow(Context.typeof(e))) {
			case TAbstract(_.get() => {name: "Void", pack: []}, _): macro {$e; null;};
			default: e;
		}
	}
}
