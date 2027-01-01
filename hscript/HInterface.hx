package hscript;

/** An interface of a script. Nothing checks its fields, it's only for `is`, `Std.isOfType` and `catch`. **/
class HInterface {
	public final name:String;
	final extend:Array<Dynamic>;

	public function new(name:String, extend:Array<Dynamic>) {
		this.name = name;
		this.extend = extend;
	}

	public function isTypeOf(type:Dynamic):Bool {
		if (this == type)
			return true;
		for (i in extend)
			if (i is HInterface && (cast i:HInterface).isTypeOf(type))
				return true;
		return false;
	}

	public function toString():String {
		return name;
	}
}
