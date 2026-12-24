{
  name: "tetris"
  version: "0.1.2"
  description: "TUI Tetris with idle gravity via main-VM TUI timers"
  author: "Pyro TUI Tetris contributors"
  min_pyro: "0.5.106"
  entry: "init.lua"
  vm: "main"
  standalone: true

  activation: {
    on_command: {
      "tetris:play"
    }
  }

  commands: {
    { id: "tetris:play", desc: "Tetris: Play" }
  }

  permissions: {}
}
