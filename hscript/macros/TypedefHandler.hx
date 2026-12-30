package hscript.macros;

#if macro
import haxe.io.Bytes;
import haxe.macro.Context;
import haxe.macro.Type;
import haxe.macro.TypeTools;

/**
	Keeps what's gone when the program runs, but that scripts can ask for: what typedefs are, the values of
	`static inline` variables, and which abstracts are made of a class
**/
class TypedefHandler {
	public static function init() {
		if(Context.defined("display")) return;
		Context.onGenerate(onGenerate);
	}

	static function onGenerate(types:Array<Type>) {
		var typedefs = [], constants = [], abstracts = [];
		for(t in types) switch(t) {
			case TType(ref, _):
				var td = ref.get();
				if(!td.isPrivate) typedefs.push(getPath(td) + "=" + getTarget(t));
			case TAbstract(_.get() => a, _) if(!a.isPrivate):
				switch(TypeTools.follow(a.type)) {
					case TInst(_.get() => c, _) if(!c.kind.match(KTypeParameter(_))): abstracts.push(getPath(c) + "=" + getPath(a));
					default:
				}
			case TInst(_.get() => c, _) if(!c.isPrivate && !c.isExtern):
				for(f in c.statics.get()) if(f.isPublic && f.kind.match(FVar(AccInline, _))) {
					var value = getConstant(f.expr());
					if(value != null) constants.push(getPath(c) + "." + f.name + "=" + haxe.Serializer.run(value));
				}
			default:
		}
		Context.addResource("hscript_typedefs", Bytes.ofString(typedefs.join("\n")));
		Context.addResource("hscript_constants", Bytes.ofString(constants.join("\n")));
		Context.addResource("hscript_abstracts", Bytes.ofString(abstracts.join("\n")));
	}

	// Structures and functions have nothing to import
	static function getTarget(t:Type):String {
		return switch(TypeTools.follow(t)) {
			case TInst(_.get() => c, _) if(!c.kind.match(KTypeParameter(_))): getPath(c);
			case TEnum(_.get() => e, _): getPath(e);
			case TAbstract(_.get() => a, _):
				var real = a.meta.has(":multiType") ? TypeTools.followWithAbstracts(t) : null;
				switch(real) {
					case TInst(_.get() => c, _): getPath(c);
					default: getPath(a);
				}
			default: "";
		}
	}

	static function getConstant(e:TypedExpr):Dynamic {
		return switch(e?.expr) {
			case TConst(TInt(v)): v;
			case TConst(TFloat(v)): Std.parseFloat(v);
			case TConst(TString(v)): v;
			case TConst(TBool(v)): v;
			case TCast(e, _) | TParenthesis(e) | TMeta(_, e): getConstant(e);
			case TUnop(OpNeg, _, e): var v:Dynamic = getConstant(e); v == null ? null : -v;
			default: null;
		}
	}

	static function getPath(type:BaseType):String {
		return type.pack.concat([type.name]).join(".");
	}
}
#end
