#global namespace FloatDefaultCrossFile

// Called from 'float_default_cross_file_use.swg'. 'T' is deduced from the default, whose
// clone lives in this file's syntax tree, not in the caller's.

func(T) half(value: T = 1.5)->T => value

func(T) scaled(value: T, factor: T = 0.5)->T => value * factor
