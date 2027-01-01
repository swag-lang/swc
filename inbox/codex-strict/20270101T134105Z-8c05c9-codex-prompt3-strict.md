Correction: the closure captures ref task. Strict rejects it as escaping_view even though task.take follows and joins. The Task pointer is not sendable. Does this overlap your tasks.swg work?
