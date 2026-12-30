package hscript.macros;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;

using haxe.macro.TypeTools;

/**
	Remembers which functions of a class its children can override: public, without a result and without optional
	arguments, as their default values aren't known in other modules. Every function would make the program a lot bigger.
**/
class InheritedFields {
	static final functions:Map<String, Map<String, Array<FunctionArg>>> = [];

	/** Has to be called for every class, parents are built before their children **/
	public static function add(cl:ClassType, fields:Array<Field>) {
		var known = getParent(cl)?.copy() ?? [];
		for(f in fields) switch(f.kind) {
			case FFun(fun):
				if(Lambda.exists([AStatic, AInline, AFinal, ADynamic, AExtern, AMacro, AOverload], a -> f.access.contains(a))) known.remove(f.name);
				else if(!known.exists(f.name) && f.access.contains(APublic) && f.name != "new" && (fun.params?.length ?? 0) == 0 && fun.ret != null && fun.ret.match(TPath({name: "Void"}))) {
					var args = getArguments(fun, f.pos);
					if(args != null) known.set(f.name, args);
				}
			default:
		}
		functions.set(getPath(cl), known);
	}

	public static function get(cl:ClassType):Array<Field> {
		return [for(name => args in getParent(cl) ?? []) {
			name: name,
			pos: Context.currentPos(),
			meta: [],
			access: [APublic, AOverride],
			kind: FFun({args: args.copy(), ret: macro:Void, expr: macro {}})
		}];
	}

	static function getParent(cl:ClassType):Map<String, Array<FunctionArg>> {
		return cl.superClass == null ? null : functions.get(getPath(cl.superClass.t.get()));
	}

	// With the whole path of their types, as the children don't have the same imports
	static function getArguments(fun:Function, pos:Position):Array<FunctionArg> {
		var args:Array<FunctionArg> = [];
		for(a in fun.args) {
			if(a.opt || a.value != null || a.type == null) return null;
			var type = Context.resolveType(a.type, pos);
			if(!isReachable(type)) return null;
			args.push({name: a.name, type: type.toComplexType()});
		}
		return args;
	}

	static function isReachable(t:Type):Bool {
		return switch(t) {
			case TInst(_.get() => {kind: KTypeParameter(_)}, _): false;
			case TInst(_.get() => c, params): isPublic(c, params);
			case TEnum(_.get() => e, params): isPublic(e, params);
			case TAbstract(_.get() => a, params): isPublic(a, params);
			case TType(_.get() => t, params): isPublic(t, params);
			case TFun(args, ret): isReachable(ret) && !Lambda.exists(args, a -> !isReachable(a.t));
			case TDynamic(_): true;
			default: false;
		}
	}

	static function isPublic(type:BaseType, params:Array<Type>):Bool {
		return !type.isPrivate && !Lambda.exists(params, p -> !isReachable(p));
	}

	static function getPath(cl:ClassType):String {
		return cl.pack.concat([cl.name]).join(".");
	}
}
#end
