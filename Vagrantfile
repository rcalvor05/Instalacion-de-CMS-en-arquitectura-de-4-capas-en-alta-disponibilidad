# -*- mode: ruby -*-
require "fileutils"

# Variables: se leen de .env; si no existe se crea a partir de .env.example
ruta_env = File.join(__dir__, ".env")
FileUtils.cp(File.join(__dir__, ".env.example"), ruta_env) unless File.exist?(ruta_env)
VARIABLES = File.readlines(ruta_env, encoding: "UTF-8")
                .map(&:strip)
                .reject { |l| l.empty? || l.start_with?("#") }
                .to_h { |l| l.split("=", 2) }

# El orden importa: Vagrant crea las máquinas de arriba abajo
#   nombre                 variable de IP     RAM   script
MAQUINAS = [
  ["serverdatosRafael",   "IP_DB1",         1024, "db.sh"],
  ["serverdatos2Rafael",  "IP_DB2",         1024, "db.sh"],
  ["serverdatos3Rafael",  "IP_DB3",         1024, "db.sh"],
  ["proxyBBDDRafael",     "IP_PROXY",        512, "haproxy.sh"],
  ["serverNFSRafael",     "IP_NFS",          512, "nfs.sh"],
  ["serverweb1Rafael",    "IP_WEB1",         512, "web.sh"],
  ["serverweb2Rafael",    "IP_WEB2",         512, "web.sh"],
  ["balanceadorRafael",   "IP_BALANCEADOR",  512, "balanceador.sh"],
]

Vagrant.configure("2") do |config|
  config.vm.box = "debian/bookworm64"
  # No hace falta carpeta compartida: las variables se pasan al script
  config.vm.synced_folder ".", "/vagrant", disabled: true

  MAQUINAS.each do |nombre, ip, memoria, script|
    config.vm.define nombre do |m|
      m.vm.hostname = nombre
      # Red interna de VirtualBox: el anfitrión no llega a ella
      m.vm.network "private_network", ip: VARIABLES[ip], virtualbox__intnet: "red_interna_rafael"
      # Solo el balanceador queda expuesto
      if nombre == "balanceadorRafael"
        m.vm.network "forwarded_port", guest: 80, host: VARIABLES["PUERTO_HOST"].to_i
      end
      m.vm.provider "virtualbox" do |vb|
        vb.name = nombre
        vb.memory = memoria
      end
      m.vm.provision "shell", path: "scripts/#{script}", env: VARIABLES
    end
  end
end
