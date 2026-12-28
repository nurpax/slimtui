import slimtui
from slimtui import Key


class Counter:
    def __init__(self) -> None:
        self.value = 0
        self.step_by_ten = False

    def draw(self, tui: slimtui.Context) -> None:
        tui.text("Counter")
        self.step_by_ten = tui.checkbox("Step by ten", self.step_by_ten).value
        step = 10 if self.step_by_ten else 1
        if tui.button("Increment"):
            self.value += step
        tui.same_line()
        if tui.button("Decrement"):
            self.value -= step
        tui.text(f"Value: {self.value}")
        if tui.button("Quit", shortcut=Key.char("q")):
            tui.request_quit()


if __name__ == "__main__":
    slimtui.Context().run(Counter().draw)
