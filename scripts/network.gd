extends Node

const PLAYER = preload("uid://bc1ek0bvbgna2")
const TUBE_CONTEXT = preload("uid://chqw3jdoon6c1")

var enet_peer := ENetMultiplayerPeer.new()
var tube_client := TubeClient.new()
var tube_enabled = true

var puerto_actual: int = 9999
var ip_local: String = '127.0.0.1'
var otro_ip :bool = false
var en_lobby: bool = false

# para la pantalla de carga
var cargando: bool = false
var jugadores_listos: Dictionary = {}  # peer_id -> bool
var total_jugadores: int = 0
var pantalla_carga_actual: CanvasLayer = null
const PANTALLA_CARGA = preload("uid://bym6i52jnwycp")

# PAUSA MULTIJUGADOR
var pausa_activa: bool = false
var peer_que_pauso: int = 0

# temporizador de time out de espera
var _timeout_conexion : SceneTreeTimer  = null

# variables para el PING de conexion
var _ping_actual: int = 0
var _ultimo_ping_enviado:int = 0
var _timer_ping:Timer = null
const INTERVALO_PING :=1.0 # cada un segundo se actualiza

# banderas de crear session y unir n tube
var _uniendo_sesion = false
var _creando_sesion: bool = false


func _ready() -> void:
	if tube_enabled:
		tube_client.context = TUBE_CONTEXT
		get_tree().root.add_child.call_deferred(tube_client)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	multiplayer.connection_failed.connect(_on_conexion_fallida)
	
	Network.tube_client.error_raised.connect(_on_tube_error_raised)

	
	# timer para medir el ping
	_timer_ping = Timer.new()
	_timer_ping.wait_time = INTERVALO_PING
	_timer_ping.autostart = true
	_timer_ping.timeout.connect(_enviar_ping)
	add_child(_timer_ping)
	
	
	_actualizar_ip_local()

func _enviar_ping()->void:
	# cada usuario envia un ping al host para medir la conexion
	if not multiplayer.has_multiplayer_peer():
		return
	if multiplayer.is_server():
		return # el host no se mide a si mismo
	var peer = multiplayer.multiplayer_peer
	if peer == null:
		return
	if peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return
	_ultimo_ping_enviado = Time.get_ticks_msec()
	_ping_servidor.rpc_id(1, _ultimo_ping_enviado)

# MANEJO DE SEÑALES
func _conectar_señales_lobby() -> void:
	"""Conecta las señales de lobby solo si no están conectadas"""
	if not multiplayer.peer_connected.is_connected(_on_peer_connected_lobby):
		multiplayer.peer_connected.connect(_on_peer_connected_lobby)
	if not multiplayer.peer_disconnected.is_connected(_on_peer_disconnected_lobby):
		multiplayer.peer_disconnected.connect(_on_peer_disconnected_lobby)

func _desconectar_señales_lobby() -> void:
	"""Desconecta las señales de lobby si están conectadas"""
	if multiplayer.peer_connected.is_connected(_on_peer_connected_lobby):
		multiplayer.peer_connected.disconnect(_on_peer_connected_lobby)
	if multiplayer.peer_disconnected.is_connected(_on_peer_disconnected_lobby):
		multiplayer.peer_disconnected.disconnect(_on_peer_disconnected_lobby)

# LIMPIEZA DE PEER
func _asegurar_peer_offline() -> void:
	if multiplayer.multiplayer_peer == null:
		multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
		print("[Network] peer offline restaurado")

func tube_create():
	if _creando_sesion:
		return
	_creando_sesion = true
	_limpiar_multiplayer_peer()
	
	if tube_client.session_id != "":
		tube_client.leave_session()
		await get_tree().process_frame
	en_lobby = true
	_conectar_señales_lobby()
	if not tube_client.session_created.is_connected(_on_tube_creado):
		tube_client.session_created.connect(_on_tube_creado)
	# se maneja un time para verificar que si aun no se conecta en 10 segundos es un probema de internet
	var tiempo_inicio = Time.get_ticks_msec()
	tube_client.create_session()
	
	while _creando_sesion:
		if Time.get_ticks_msec() - tiempo_inicio > 10000:  # 10s
			_creando_sesion = false
			GlobalSignal.error_timeout_conexion.emit(
				"No se pudo crear la sesión.\nVerificá tu conexión a internet."
			)
			return
		await get_tree().process_frame

func _on_tube_creado():
	_creando_sesion = false

func tube_join(session_id: String):
	if _uniendo_sesion:
		return
	_uniendo_sesion = true
	
	_limpiar_multiplayer_peer()
	
	# cerrar cualquier sesion previa de Tube
	if tube_client.session_id != "":
		tube_client.leave_session()
		await get_tree().process_frame
		await get_tree().process_frame 
	_limpiar_multiplayer_peer()
	en_lobby = true
	_conectar_señales_lobby()
	tube_client.join_session(session_id)
	_iniciar_timeout_conexion(10.0)

func _actualizar_ip_local() -> void:
	if not otro_ip:
		var ips = IP.get_local_addresses() # obtener el ip
		for ip in ips:
			if ip.begins_with("192.168.") or ip.begins_with("10.") or ip.begins_with("172."):
				ip_local = ip
				break
		if ip_local == "127.0.0.1" and ips.size() >0:
			ip_local = ips[0]
			print("ip detectada: ", ip_local)
	#else:
		#print("la ip elegida por el usuario es: ", ip_local)


#aca comienza el servidor LAN
func empezar_servidor_lan(puerto: int = 9999):
	_limpiar_multiplayer_peer()
	en_lobby = true
	puerto_actual=puerto
	_conectar_señales_lobby() #CONECTA SEÑALES DE CUANDO UN JUGADOR SE CONECTA Y CUANDO UN JUGADOR SE DESCONECTA 
	
	var error = enet_peer.create_server(puerto_actual)
	if error != OK:
		match  error:
			ERR_ALREADY_IN_USE:
				GlobalSignal.error_puerto_en_uso.emit()
			ERR_CANT_CREATE:
				GlobalSignal.error_conexion.emit("No se pudo crear el servidor.\nVerificá permisos del firewall.")
			_:
				GlobalSignal.error_conexion.emit("Error desconocido: " + str(error)) # se emite el error de conexion para poder manejarlo en el hud
		return false
		
	multiplayer.multiplayer_peer = enet_peer

	#_iniciar_timeout_conexion(8.0)
	await get_tree().create_timer(0.5).timeout 
	return true

func unirse_servidor_lan(direccion_ip:String, puerto:int)-> bool:
	_limpiar_multiplayer_peer()
	en_lobby = true
	puerto_actual = puerto
	var error = enet_peer.create_client(direccion_ip, puerto)
	if error != OK:
		var mensaje = "No se pudo conectar a " + direccion_ip + ":" + str(puerto) + ".\n"
		match error:
			ERR_CANT_CONNECT:
				mensaje += "No se pudo conectar. Verifica la IP y el puerto."
			ERR_ALREADY_IN_USE:
				mensaje += "Ya hay una conexión activa."
			_:
				mensaje += "Código de error: " + str(error)
		GlobalSignal.errour_conexion.emit(mensaje)
		return false
		
	multiplayer.multiplayer_peer = enet_peer
	_conectar_señales_lobby()
	if not multiplayer.connected_to_server.is_connected(_on_connected_to_server_lobby):
		multiplayer.connected_to_server.connect(_on_connected_to_server_lobby)
	_iniciar_timeout_conexion(8.0) 
	return true

# LIMPIEZA DE SEÑALES EN MULTIJUGADOR
func _limpiar_multiplayer_peer() -> void:
	_desconectar_señales_lobby()
	
	if multiplayer.multiplayer_peer:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	
	# Recrear el ENetMultiplayerPeer para evitar que quede "sucio"
	enet_peer = ENetMultiplayerPeer.new()

# ESPERAR A QUE EL PEER SE GENERE ANTES DE CONTINUAR
func _esperar_peer_listo(timeout: float = 5.0) -> bool: #epera a que multiplayer.multiplayer_peer este asignado
	var tiempo_inicio = Time.get_ticks_msec()
	var tiempo_max = timeout * 1000.0
	
	while multiplayer.multiplayer_peer == null:
		if Time.get_ticks_msec() - tiempo_inicio > tiempo_max:
			return false
		await get_tree().process_frame
	
	return true

# ------------------------------------------------------------
# LOBBY HANDLERS
# ------------------------------------------------------------

func _on_peer_connected_lobby(peer_id: int):
	if GlobalJuego and not GlobalJuego.session_info.has(peer_id):
		GlobalJuego.session_info[peer_id] = {
			"score": 0,
			"username": "Jugador " + str(peer_id),
			"salud": GlobalJuego.SALUD_DEFAULT,
			"personaje":0,
			"ping":0,
			"inventario":[]
		}

func _on_peer_disconnected_lobby(peer_id: int):
	if GlobalJuego and GlobalJuego.session_info.has(peer_id):
		GlobalJuego.session_info.erase(peer_id)

func _on_connected_to_server_lobby():
	_uniendo_sesion = false # se resetean banderas
	_creando_sesion = false
	
	if _timeout_conexion: # si existe el timeout, cancelarlo
		if _timeout_conexion.timeout.is_connected(_on_timeout_conexion):
			_timeout_conexion.timeout.disconnect(_on_timeout_conexion)
		_timeout_conexion = null
	

	var peer_id = multiplayer.get_unique_id()
	if GlobalJuego and not GlobalJuego.session_info.has(peer_id):
		GlobalJuego.session_info[peer_id] = {
			"score": 0,
			"username": GlobalJuego.nombre_jugador if GlobalJuego.nombre_jugador != "" else "Jugador " + str(peer_id),
			"salud": GlobalJuego.SALUD_DEFAULT,
			"personaje":0,
			"ping":0,
			"inventario":[]
		}

@rpc("any_peer", "call_local", "reliable")
func _solicitar_info_jugador():
	var solicitante_id = multiplayer.get_remote_sender_id()
	var mi_id = multiplayer.get_unique_id()
	
	var mi_info = GlobalJuego.session_info.get(mi_id, {})
	if mi_info.is_empty():
		mi_info = {
			"username": GlobalJuego.nombre_jugador,
			"personaje": 0,
			"listo": false,
			"score": 0,
			"salud": GlobalJuego.SALUD_DEFAULT,
			"ping":0,
			"inventario":[],
			"armas_actuales":[0,0]
		}
	
	_enviar_info_jugador.rpc_id(solicitante_id, mi_id, mi_info)

@rpc("any_peer", "call_local", "reliable")
func _enviar_info_jugador(peer_id: int, info_jugador: Dictionary):	
	var lobby = get_tree().get_first_node_in_group("lobby")
	if not lobby:
		return
	
	# Delegar al lobby
	lobby._procesar_info_jugador(peer_id, info_jugador)



@rpc("any_peer", "call_local", "reliable")
func _solicitar_info_jugadores():
	if not multiplayer.is_server():
		return
	
	var solicitante_id = multiplayer.get_remote_sender_id()
	var lobby = get_tree().get_first_node_in_group("lobby")
	if not lobby:
		return
	
	lobby._responder_info_jugadores(solicitante_id)
	
@rpc("authority", "call_local", "reliable")
func _replicar_estado_listo(peer_id_jugador: int, estado: bool):
	
	var lobby = get_tree().get_first_node_in_group("lobby")
	if not lobby:
		return
	lobby._procesar_estado_listo(peer_id_jugador, estado)


# ACTUALIZAR Y SINCRONIZAR CAMBIO DE ARMA Y PEROSNAJE

@rpc("any_peer","reliable")
func _solicitar_cambio_pollo(peer_id:int, id_pollo:int)->void:
	if not multiplayer.is_server():
		return
	
	# el host verifica si el emisor es el correcto
	var emisor:= multiplayer.get_remote_sender_id()
	if emisor != peer_id:
		return
		
	var lobby = get_tree().get_first_node_in_group("lobby")
	if lobby and lobby.has_method("_procesar_cambio_pollo"):
		lobby._procesar_cambio_pollo(peer_id,id_pollo)

@rpc("authority","call_local","reliable")
func _replicar_cambio_pollo(peer_id:int,id_pollo:int) ->void:
	var lobby = get_tree().get_first_node_in_group("lobby")
	if lobby and lobby.has_method("_aplicar_cambio_pollo"):
		lobby._aplicar_cambio_pollo(peer_id, id_pollo)



@rpc("any_peer", "call_local", "reliable")
func _sincronizar_cambio_personaje_arma(peer_id_jugador: int, id_personaje: int,id_arma:int):
	var lobby = get_tree().get_first_node_in_group("lobby")
	if not lobby:
		return
	lobby._procesar_cambio_personaje_arma(peer_id_jugador, id_personaje, id_arma)

@rpc("authority", "call_local", "reliable")
func _iniciar_carga():

	iniciar_partida_desde_lobby()
	var lobby = get_tree().get_first_node_in_group("lobby")
	if lobby:
		lobby._procesar_inicio_partida()
	
	await get_tree().process_frame
	await get_tree().process_frame
	
	# Iniciar carga sincronizada
	iniciar_carga_sincronizada(GlobalJuego.session_info.keys())
	
	# Liberar el lobby
	if lobby and is_instance_valid(lobby):
		#await get_tree().create_timer(1.0).timeout
		lobby.queue_free()


@rpc("authority", "call_local", "reliable")
func _iniciar_partida():
	var lobby = get_tree().get_first_node_in_group("lobby")
	if lobby:
		lobby._comenzar_partida()

func iniciar_partida_un_jugador() ->void:
	en_lobby = false
	GlobalJuego.semilla_mapa = randi()
	# cargamos el mundo (reusa tu funcion existente)
	await _cargar_mundo_local_single()
	
	# creamos al jugador 1 con el pollo elegido
	var mundo = obtener_mundo_actual()
	if mundo:
		var info: Dictionary = GlobalJuego.session_info[1]
		var username: String = info.get("username", "Jugador 1")
		var id_pollo: int = info.get("personaje", 0)
		
		var posicion := Vector3(30, 5, 30)
		if mundo.has_method("obtener_posicion_spawn"):
			posicion = mundo.obtener_posicion_spawn(0, 1)
		
		crear_jugador_en_mundo(mundo, 1, username, posicion, id_pollo)
		GlobalJuego.fase_actual = GlobalJuego.FaseJuego.OLEADA
		GlobalJuego.esta_pausado = false
		if mundo.has_method("reanudar_gameplay"):
			mundo.reanudar_gameplay()
		# Disparar el ciclo de fases en la UI del jugador
		var ui = mundo.get_node_or_null("1").get_node_or_null("Player_UI") if mundo.get_node_or_null("1") else null
		if ui and ui.has_method("iniciar_ciclo_de_fases"):
			ui.iniciar_ciclo_de_fases()
		# Arrancar el timer de enemigos
		if mundo.has_method("reanudar_gameplay"):
			mundo.reanudar_gameplay()


# version simplificada de _cargar_mundo_local sin pantalla de carga ni notificar_listo
func _cargar_mundo_local_single() -> void:
	var MUNDO = load("uid://yubh30707eb7")
	
	var mundo_existente = obtener_mundo_actual()
	if not mundo_existente:
		var nuevo_mundo = MUNDO.instantiate()
		nuevo_mundo.name = "Mundo"
		nuevo_mundo.add_to_group("mundo")
		get_tree().current_scene.add_child(nuevo_mundo)
		
		# esperamos dos frames para que el mundo termine de inicializarse
		await get_tree().process_frame
		await get_tree().process_frame

# ------------------------------------------------------------
# ESTADO LISTO DE PANEL JUGADOR
# ------------------------------------------------------------

# RPC para notificar a todos sobre el estado de listo
@rpc("any_peer", "call_local", "reliable")
func _notificar_estado_listo(peer_id_jugador: int, estado: bool):
	var lobby = get_tree().get_first_node_in_group("lobby")
	if lobby:
		lobby.actualizar_estado_listo(peer_id_jugador, estado)



# ------------------------------------------------------------
# PARTIDA - CREACIÓN DE JUGADORES
# ------------------------------------------------------------

func iniciar_partida_desde_lobby(): #Cambia del lobby al modo partida
	en_lobby = false
	
	# Desconectar señales de lobby
	if multiplayer.peer_connected.is_connected(_on_peer_connected_lobby):
		multiplayer.peer_connected.disconnect(_on_peer_connected_lobby)
	if multiplayer.peer_disconnected.is_connected(_on_peer_disconnected_lobby):
		multiplayer.peer_disconnected.disconnect(_on_peer_disconnected_lobby)
	
	# Conectar señales de partida
	multiplayer.peer_connected.connect(_on_peer_connected_partida)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected_partida)

func crear_todos_los_jugadores(): #SOLO EL HOST llama a esta función
	if not multiplayer.is_server():
		return
	
	# Esperar a que el mundo exista
	await get_tree().create_timer(0.5).timeout
	
	var mundo = obtener_mundo_actual()
	if not mundo:
		return
	
	# calcular posiciones en base 
	var peer_ids = GlobalJuego.session_info.keys()
	var total = peer_ids.size()
	GlobalJuego.cant_jugadores = total
	for i in range(total):
		var peer_id = peer_ids[i]
		var info_peer: Dictionary = GlobalJuego.session_info[peer_id]
		var username: String = info_peer.get("username", "Jugador " + str(peer_id))
		var id_pollo: int = info_peer.get("personaje", 0)
		
		# obtener posicion desde el mundo procedural
		# posicion jugadores
		var posicion: Vector3
		if mundo.has_method("obtener_posicion_spawn"):
			posicion = mundo.obtener_posicion_spawn(i, total)
		else:
			# Fallback: posición por defecto
			posicion = Vector3(30, 5, 30)
		
		
		# Crear localmente
		crear_jugador_en_mundo(mundo, peer_id, username, posicion,id_pollo)
		cambiar_fase_rpc.rpc(GlobalJuego.FaseJuego.OLEADA)
		# Notificar a todos los clientes
		spawnear_jugador_rpc.rpc(peer_id, username, posicion,id_pollo)

func crear_jugador_en_mundo(mundo: Node, peer_id: int, username: String, posicion: Vector3,id_pollo:int):
	
	for child in mundo.get_children():
		if child.name == str(peer_id): #si el jugador ya existe n el mundo, no se debe crear
			return
	var jugador = PLAYER.instantiate()
	jugador.name = str(peer_id)
	jugador.position = posicion
	jugador.set_multiplayer_authority(peer_id)
	
	if GlobalJuego.un_jugador:
		jugador.set_multiplayer_authority(1)
	else:
		jugador.set_multiplayer_authority(peer_id)

	mundo.add_child(jugador, true)
	
	var nameplate = jugador.get_node_or_null("Nameplate") # aca se configura el nombre
	if nameplate:
		nameplate.text = username
	
	if jugador.has_method("crear_pollo_en_red"):
		jugador.crear_pollo_en_red(id_pollo)
		if GlobalJuego.un_jugador:
			# Single: llamar directo, sin RPC
			if mundo.has_method("reanudar_gameplay"):
				mundo.reanudar_gameplay()
			# Disparar el ciclo de fases en la UI
			var ui = jugador.get_node_or_null("Player_UI")
			if ui and ui.has_method("iniciar_ciclo_de_fases"):
				ui.iniciar_ciclo_de_fases()
			GlobalJuego.fase_actual = GlobalJuego.FaseJuego.OLEADA
		else:
			# Multi: por RPC como ya hacías
			cambiar_fase_rpc.rpc(GlobalJuego.FaseJuego.OLEADA)
	else:
		push_warning("El jugador no tiene crear_pollo_en_red()")
	
	
func obtener_mundo_actual() -> Node:
	var mundo = get_tree().current_scene.get_node_or_null("Mundo")
	if mundo:
		return mundo
	
	# Buscar en grupo
	var mundos = get_tree().get_nodes_in_group("mundo")
	if mundos.size() > 0:
		return mundos[0]
	
	# Buscar cualquier Node3D
	for child in get_tree().current_scene.get_children():
		if child is Node3D:
			return child
	
	return null

func _on_peer_connected_partida(peer_id: int):
	if GlobalJuego and not GlobalJuego.session_info.has(peer_id):
		GlobalJuego.session_info[peer_id] = {
			"score": 0,
			"username": "Jugador " + str(peer_id),
			"salud": GlobalJuego.SALUD_DEFAULT,
			"personaje":0,
			"ping":0,
			"inventario":[]
		}

func _on_peer_disconnected_partida(peer_id: int):
	if peer_id == 1:
		if not multiplayer.is_server():
			_volver_al_menu_por_desconexion_host()
		return
	eliminar_jugador(peer_id)
	# si el que pauso se desconecta, despausar
	if multiplayer.is_server() and pausa_activa and peer_id == peer_que_pauso:
		pausa_activa = false
		peer_que_pauso = 0
		_aplicar_pausa.rpc(false, 0)
	
	#limpiar el peer del session info
	if GlobalJuego and GlobalJuego.session_info.has(peer_id):
		GlobalJuego.session_info.erase(peer_id)
		# emite señal para que la UI se actualice
		GlobalSignal.sesion_actualizada.emit(GlobalJuego.session_info)
	
	eliminar_jugador(peer_id)

func _on_server_disconnected():
	# cunado se pierde la conexion con el host se reenvia al menu
	if multiplayer.is_server():
		return
	# si estamos en la pantalla de perder no quiero que se regrese al menu por desconexion
	if GlobalJuego.en_pantalla_perder:
		return	
	_volver_al_menu_por_desconexion_host()

func _volver_al_menu_por_desconexion_host():
	# resetear variables
	_uniendo_sesion = false
	_creando_sesion = false
	
	# Limpiar la conexión
	if multiplayer.multiplayer_peer:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	
	# volver al menú principal
	await get_tree().create_timer(0.5).timeout
	get_tree().reload_current_scene()

func eliminar_jugador(peer_id):
	var mundo = obtener_mundo_actual()
	if mundo:
		var jugador = mundo.get_node_or_null(str(peer_id))
		if jugador:
			jugador.queue_free()

func leave_server():
	# resetear variables
	_uniendo_sesion = false
	_creando_sesion = false
	GlobalJuego.en_pantalla_perder =false 
	
	if tube_enabled and tube_client and tube_client.session_id != "":
		tube_client.leave_session()
		
	if multiplayer.multiplayer_peer:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	
	GlobalJuego.resetear_estado_partida()
	await _limpiar_todo_antes_de_recargar()
	get_tree().reload_current_scene()


func _limpiar_todo_antes_de_recargar() -> void:
	# 1. Destruir el lobby si existe
	var lobby = get_tree().get_first_node_in_group("lobby")
	if lobby and is_instance_valid(lobby):
		lobby.queue_free()

	# 2. Destruir el mundo si existe
	var mundo = obtener_mundo_actual()
	if mundo and is_instance_valid(mundo):
		mundo.queue_free()

	# 3. Cualquier otro "CanvasLayer" de UI de partida que se haya agregado
	#    a root (por ejemplo pantalla_carga, pantalla_perder, etc.)
	for child in get_tree().root.get_children():
		if child == get_tree().current_scene:
			continue  # no destruir la escena actual
		if child is CanvasLayer and child.name in ["PantallaCarga", "PantallaPerder", "Lobby"]:
			child.queue_free()

	# 4. Esperar un frame para que queue_free() se procese
	await get_tree().process_frame

# MANEJO DE ERRORES:

func _iniciar_timeout_conexion(segundos: float = 8.0) -> void:
	# Cancelar timeout anterior si existe
	if _timeout_conexion:
		_timeout_conexion.timeout.disconnect(_on_timeout_conexion)
	
	_timeout_conexion = get_tree().create_timer(segundos)
	_timeout_conexion.timeout.connect(_on_timeout_conexion)
	
	
func _on_timeout_conexion() -> void:
	# resetear variables
	_uniendo_sesion = false
	_creando_sesion = false
	
	# Si seguimos en lobby y NO estamos conectados, es un timeout
	if not en_lobby:
		return
	
	# En LAN: comprobar si ya estamos conectados
	if multiplayer.multiplayer_peer is ENetMultiplayerPeer:
		var status = multiplayer.multiplayer_peer.get_connection_status()
		if status == MultiplayerPeer.CONNECTION_CONNECTED:
			return  # Ya estamos conectados, no es timeout
	elif multiplayer.multiplayer_peer is WebRTCMultiplayerPeer:
		# Para Tube, comprobar si estamos conectados al servidor
		if multiplayer.has_multiplayer_peer() and multiplayer.get_unique_id() != 0:
			return
	
	# No nos conectamos a tiempo
	var mensaje = "Tiempo de espera agotado. No se pudo conectar.\n"
	mensaje += "Verifica la IP/puerto o el ID de sesión."
	
	# Limpiar conexión
	if multiplayer.multiplayer_peer:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	
	GlobalSignal.error_conexion.emit(mensaje)


func _on_conexion_fallida():
	# resetear variables
	_uniendo_sesion = false
	_creando_sesion = false
	
	if _timeout_conexion:
		if _timeout_conexion.timeout.is_connected(_on_timeout_conexion):
			_timeout_conexion.timeout.disconnect(_on_timeout_conexion)
		_timeout_conexion = null
	
	var mensaje = "No se pudo conectar al servidor.\n"
	mensaje += "Verifica que la IP y el puerto sean correctos,\n"
	mensaje += "y que el host esté ejecutando el juego."
	
	# Limpiar conexión
	if multiplayer.multiplayer_peer:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	
	GlobalSignal.error_conexion.emit(mensaje)

func _on_tube_error_raised(code: int, message: String) -> void:
	GlobalSignal.error_conexion.emit(
		"Error de sesión: " + message + "\n(Código: " + str(code) + ")"
	)

@rpc("authority", "reliable")
func _error_lobby_lleno() -> void:
	GlobalSignal.error_conexion.emit("La sala está llena (máximo 4 jugadores).")

# ------------------------------------------------------------
# MANEJO DE FASES DEL JUEGI
# ------------------------------------------------------------
 # solo el host pide a todos cambiar de fase

@rpc("authority","call_local","reliable")
func cambiar_fase_rpc(nueva_fase:int)->void:
	GlobalJuego.fase_actual = nueva_fase as GlobalJuego.FaseJuego
	# actualizar al jugador local que cambio la fase
	var ui = _obtener_ui_local()
	if ui and ui.has_method("_on_fase_cambiada"):
		ui._on_fase_cambiada(nueva_fase)
	
	if nueva_fase == GlobalJuego.FaseJuego.CARGANDO:
		_iniciar_carga_nueva_oleada()

func _iniciar_carga_nueva_oleada():
	iniciar_carga_sincronizada(GlobalJuego.session_info.keys())
	

# el host llama a esto cuando el timer de oleada llega a 0
func host_iniciar_tienda() -> void:
	if not multiplayer.is_server():
		return
	if GlobalJuego.esta_pausado:
		return
	var mundo = obtener_mundo_actual()
	if mundo:
		if mundo.has_method("limpiar_enemigos"):
			mundo.limpiar_enemigos()
		if mundo.has_method("pausar_gameplay"):
			mundo.pausar_gameplay()
	GlobalJuego.reiniciar_vida_todos()
	resetear_vida_todos_rpc.rpc()
	cambiar_fase_rpc.rpc(GlobalJuego.FaseJuego.TIENDA)
	# puntajes para la tienda
	var puntajes := GlobalJuego._contruir_puntajes_ordenados()
	_tienda_abierta_rpc.rpc(puntajes)

@rpc("authority", "call_local", "reliable")
func _tienda_abierta_rpc(puntajes: Array) -> void:
	GlobalSignal.tienda_abierta.emit(puntajes)

# el host llama a esto cuando el timer de tienda llega a 0
func host_iniciar_carga_nueva_oleada() -> void:
	if not multiplayer.is_server():
		return
	if GlobalJuego.esta_pausado:
		return
	_preparar_nueva_oleada() # directo a oleada sin mostrar pantalla de carga
	

func _preparar_nueva_oleada()->void:
	if not multiplayer.is_server():
		return
	
	#primero semilla
	GlobalJuego.semilla_mapa  = randi()
	_replicar_semilla.rpc(GlobalJuego.semilla_mapa) # se replica la semilla a los demas jugadores
	var mundo = obtener_mundo_actual()
	if not mundo:
		return
	if mundo.has_method("regenerar_mapa_nueva_oleada"):
		await mundo.regenerar_mapa_nueva_oleada(GlobalJuego.semilla_mapa)
	
	await reposicionar_jugadores()
	

	# se incrementa la oleada y se replica
	GlobalJuego.oleada+=1
	_actualizar_oleada_rpc.rpc(GlobalJuego.oleada)
	# se cambia la fase de TIENDA a OLEADA y se avisa
	cambiar_fase_rpc.rpc(GlobalJuego.FaseJuego.OLEADA)
	GlobalSignal.emit_signal("cambia_oleada")

func reposicionar_jugadores():
	if not multiplayer.is_server():
		return
	var mundo = obtener_mundo_actual()
	if not mundo:
		return
	var peers_ids=GlobalJuego.session_info.keys()
	var total_peers = peers_ids.size()
	for i in range(total_peers):
		var peer_id = peers_ids[i]
		var jugador=mundo.get_node_or_null(str(peer_id))
		if not jugador:
			continue
		var posicion=mundo.obtener_posicion_spawn(i,total_peers)
		
		_mover_jugador_rpc.rpc(peer_id,posicion)
	await get_tree().process_frame

@rpc("authority", "call_local", "reliable")
func _mover_jugador_rpc(peer_id: int, nueva_posicion: Vector3) -> void:
	var mundo = obtener_mundo_actual()
	if not mundo:
		return
	var jugador = mundo.get_node_or_null(str(peer_id))
	if jugador:
		jugador.global_position = nueva_posicion
		# reseteamos velocidad para que no siga "cayendo" con la velocidad vieja
		if "velocity" in jugador:
			jugador.velocity = Vector3.ZERO

func _obtener_ui_local() -> Node:
	# buscamos el jugador local en el mundo
	var mundo = obtener_mundo_actual()
	if not mundo:
		return null
	var mi_id = multiplayer.get_unique_id()
	var jugador = mundo.get_node_or_null(str(mi_id))
	if jugador:
		return jugador.get_node_or_null("Player_UI")
	return null

# ------------------------------------------------------------
# RESETEO DE VIDA ENTRE OLEADAS
# ------------------------------------------------------------

@rpc("authority","call_local","reliable")
func resetear_vida_todos_rpc() ->void:
	for jugador in get_tree().get_nodes_in_group("Jugadores"):
		if not is_instance_valid(jugador):
			continue
		var peer_id = int(jugador.name)
		if not GlobalJuego.session_info.has(peer_id):
			continue
		var info:Dictionary = GlobalJuego.session_info[peer_id]
		var salud_max:int = info.get("salud_maxima",GlobalJuego.SALUD_DEFAULT)
		jugador.aplicar_salud_local(salud_max,salud_max,false)
		
		if jugador.estadoActual == Jugador.Estado.CAIDO or jugador.estadoActual == Jugador.Estado.MUERTE:
			jugador.revivir_para_tienda()
		else:
			jugador.cambiar_estado(Jugador.Estado.OLEADA)
		
		
		


# ------------------------------------------------------------
# MANEJO DE PANTALLA DE CARGA
# ------------------------------------------------------------
func iniciar_carga_sincronizada(lista_peer_ids: Array) -> void:
	"""Se llama en todos los clientes cuando empieza la carga"""
	cargando = true
	total_jugadores = lista_peer_ids.size()
	jugadores_listos.clear()
	for id in lista_peer_ids:
		jugadores_listos[id] = false
	
	if multiplayer.is_server():
		GlobalJuego.semilla_mapa = randi()
		_replicar_semilla.rpc(GlobalJuego.semilla_mapa)
		await  get_tree().create_timer(0.3).timeout
	
	# Mostrar pantalla de carga
	_mostrar_pantalla_carga(lista_peer_ids)
	
	# Cada cliente comienza a cargar el mundo
	_cargar_mundo_local()

func _mostrar_pantalla_carga(lista_peer_ids: Array) -> void:
	if pantalla_carga_actual and is_instance_valid(pantalla_carga_actual):
		pantalla_carga_actual.queue_free()
	
	pantalla_carga_actual = PANTALLA_CARGA.instantiate()
	get_tree().current_scene.add_child(pantalla_carga_actual)
	pantalla_carga_actual.configurar_jugadores(lista_peer_ids)

func _cargar_mundo_local() -> void: # cada usuario carga su mundo
	
	# precargar recursos pesados
	
	var recursos_a_precargar = [
		"uid://yubh30707eb7",  # mundo
		"uid://bc1ek0bvbgna2",  # jugador
		# ... otros recursos
	]
	
	for recurso in recursos_a_precargar:
		ResourceLoader.load_threaded_request(recurso)
	
	var todos_listos = false
	while not todos_listos:
		todos_listos = true
		for recurso in recursos_a_precargar:
			var status = ResourceLoader.load_threaded_get_status(recurso)
			if status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				todos_listos = false
				break
			elif status == ResourceLoader.THREAD_LOAD_FAILED:
				print("[NETWORK] Error cargando: ", recurso)
		
		await get_tree().process_frame
	var MUNDO = load("uid://yubh30707eb7")
	
	var mundo_existente = obtener_mundo_actual()
	if not mundo_existente:
		var nuevo_mundo = MUNDO.instantiate()
		nuevo_mundo.name = "Mundo"
		nuevo_mundo.add_to_group("mundo")
		get_tree().current_scene.add_child(nuevo_mundo)
		
		await get_tree().process_frame
		await get_tree().process_frame
	
	notificar_listo()

func notificar_listo() -> void:
	"""Cada cliente avisa al host que terminó de cargar"""
	var mi_id = multiplayer.get_unique_id()
	if mi_id == 0:
		mi_id = 1
	
	if multiplayer.is_server():
		# Si soy host, me marco listo localmente
		_marcar_jugador_listo(mi_id)
		# Y también aviso (por consistencia)
		_jugador_listo_rpc.rpc_id(1, mi_id)
	else:
		# Cliente avisa al host
		_jugador_listo_rpc.rpc_id(1, mi_id)

func _marcar_jugador_listo(peer_id: int) -> void:
	jugadores_listos[peer_id] = true
	
	# Actualizar la pantalla de carga local (host)
	if pantalla_carga_actual and is_instance_valid(pantalla_carga_actual):
		pantalla_carga_actual.marcar_jugador_listo(peer_id)
	
	# Notificar a TODOS los clientes del nuevo estado
	_actualizar_estado_carga_rpc.rpc(peer_id)
	
	# Comprobar si todos están listos
	_comprobar_todos_listos()

func _comprobar_todos_listos() -> void:
	if not multiplayer.is_server():
		return
	
	var todos_listos = true
	for peer_id in jugadores_listos.keys():
		if not jugadores_listos[peer_id]:
			todos_listos = false
			break
	
	if todos_listos:
		# Dar la orden de arrancar a todos
		_arrancar_partida_rpc.rpc()
		
# ------------------------------------------------------------
# RPC PARA SINCRONIZAR JUGADORES
# ------------------------------------------------------------
@rpc("authority", "call_local", "reliable")
func _actualizar_estado_carga_rpc(peer_id: int) -> void:
	if pantalla_carga_actual and is_instance_valid(pantalla_carga_actual):
		pantalla_carga_actual.marcar_jugador_listo(peer_id)

@rpc("authority", "call_local", "reliable")
func _arrancar_partida_rpc() -> void:
	"""Todos arrancan la partida al mismo tiempo"""
	cargando = false
	
	# Ocultar pantalla de carga
	if pantalla_carga_actual and is_instance_valid(pantalla_carga_actual):
		pantalla_carga_actual.queue_free()
	pantalla_carga_actual = null
	
	# El host crea los jugadores en el mundo
	if multiplayer.is_server():
		crear_todos_los_jugadores()
	
		
@rpc("any_peer","call_local", "reliable")
func _jugador_listo_rpc(peer_id: int) -> void:
	if not multiplayer.is_server():
		return
	
	#print("Host recibió: jugador ", peer_id, " está listo")
	_marcar_jugador_listo(peer_id)

@rpc("authority", "call_local", "reliable")
func spawnear_jugador_rpc(peer_id: int, _nombre: String, posicion: Vector3,id_pollo:int):
	
	var mundo = obtener_mundo_actual()
	if not mundo:
		return
	
	for child in mundo.get_children():
		if child.name == str(peer_id): # verificar si ya exisste el jugador en el mundo
			return
	
	var jugador = PLAYER.instantiate()
	jugador.name = str(peer_id)
	jugador.position = posicion
	jugador.set_multiplayer_authority(peer_id)

	mundo.add_child(jugador, true)
	
	# se crea el pollo elegido en cada cliente
	if jugador.has_method("crear_pollo_en_red"):
		jugador.crear_pollo_en_red(id_pollo)
		
@rpc("any_peer","call_local", "reliable")
func solicitar_sumar_monedas(peer_id: int, cantidad: int) -> void:
	if not multiplayer.is_server():
		return
	if multiplayer.get_remote_sender_id() != peer_id:
		return
	if not GlobalJuego.session_info.has(peer_id):
		return
	var score_actual: int = int(GlobalJuego.session_info[peer_id].get("score", 0))
	GlobalJuego.session_info[peer_id]["score"] = score_actual + cantidad
	GlobalJuego._replicar_session_info.rpc(GlobalJuego.session_info)
	print("se actualizaron monedas para: ", peer_id, " monedas: ", cantidad)

@rpc("authority","call_local","reliable")
func _replicar_semilla(semilla:int)->void:
	GlobalJuego.semilla_mapa = semilla
	
@rpc("authority","call_local","reliable")
func _actualizar_oleada_rpc(nueva_oleada:int) ->void:
	GlobalJuego.oleada = nueva_oleada
	GlobalSignal.emit_signal("cambia_oleada")

func _exit_tree() -> void:
	if tube_enabled:
		tube_client.leave_session()



#----------------------------------------------------- Interacciones Jugador

# al crear al pollo, se guardan los datos nuevos
func registrar_datos_pollos(peer_id:int, id_personaje:int,nueva_salud:int, nueva_salud_maxima:int,nueva_velocidad:float,nueva_resistencia:float)->void:
	# solo el host debe saber lo de todos y los demas solo actualizan
	if not GlobalJuego.un_jugador and not multiplayer.is_server():
		return
	var datos: Dictionary = GlobalJuego.session_info[peer_id]

	datos["personaje"] = id_personaje
	datos["salud"] = nueva_salud
	datos["salud_maxima"] = nueva_salud_maxima
	datos["velocidad"] = nueva_velocidad
	datos["resistencia"] = nueva_resistencia
	datos["estado"] = Jugador.Estado.OLEADA

	GlobalJuego.session_info[peer_id] = datos

	if GlobalJuego.un_jugador:
		_aplicar_datos_pollo_localmente(
			peer_id,
			id_personaje,
			nueva_salud,
			nueva_salud_maxima,
			nueva_velocidad,
			nueva_resistencia
		)
	else:
		replicar_datos_pollo.rpc(
			peer_id,
			id_personaje,
			nueva_salud,
			nueva_salud_maxima,
			nueva_velocidad,
			nueva_resistencia
		)

@rpc("authority","call_local","reliable")
func replicar_datos_pollo(peer_id: int,	id_personaje: int,	nueva_salud: int,nueva_salud_maxima: int,nueva_velocidad: float,nueva_resistencia: float) -> void:
	_aplicar_datos_pollo_localmente(
		peer_id,
		id_personaje,
		nueva_salud,
		nueva_salud_maxima,
		nueva_velocidad,
		nueva_resistencia
	)

func _aplicar_datos_pollo_localmente(peer_id: int,	id_personaje: int,	nueva_salud: int,nueva_salud_maxima: int,nueva_velocidad: float,nueva_resistencia: float) -> void:
	if not GlobalJuego.session_info.has(peer_id):
		GlobalJuego.session_info[peer_id] = {}

	GlobalJuego.session_info[peer_id]["personaje"] = id_personaje
	GlobalJuego.session_info[peer_id]["salud"] = nueva_salud
	GlobalJuego.session_info[peer_id]["salud_maxima"] = \
		nueva_salud_maxima
	GlobalJuego.session_info[peer_id]["velocidad"] = \
		nueva_velocidad
	GlobalJuego.session_info[peer_id]["resistencia"] = \
		nueva_resistencia

	GlobalSignal.datos_pollo_actualizados.emit(
		peer_id,
		id_personaje,
		nueva_salud,
		nueva_salud_maxima,
		nueva_velocidad,
		nueva_resistencia
	)

	GlobalSignal.sesion_actualizada.emit(
		GlobalJuego.session_info
	)


# ------------------------------------------------------------
# MANEJO DE PANTALLA DE PERDER (MANEJO DE PUNTOS Y REEDIRECION)
# ------------------------------------------------------------

func host_volver_al_lobby()->void:
	if not multiplayer.has_multiplayer_peer():
		return
	if not multiplayer.is_server():
		return

	# se rehabilita las señales que se habian quitado
	# iniciar_partida_desde_lobby(), porque vamos a volver a entrar al lobby.
	if not multiplayer.peer_connected.is_connected(_on_peer_connected_lobby):
		multiplayer.peer_connected.connect(_on_peer_connected_lobby)
	if not multiplayer.peer_disconnected.is_connected(_on_peer_disconnected_lobby):
		multiplayer.peer_disconnected.connect(_on_peer_disconnected_lobby)

	# desconectar las señales de partida que ya no aplican, porque estamso en lobby.
	if multiplayer.peer_connected.is_connected(_on_peer_connected_partida):
		multiplayer.peer_connected.disconnect(_on_peer_connected_partida)
	if multiplayer.peer_disconnected.is_connected(_on_peer_disconnected_partida):
		multiplayer.peer_disconnected.disconnect(_on_peer_disconnected_partida)

	# marcar que volvemos al lobby
	en_lobby = true
	pausa_activa = false
	peer_que_pauso = 0

	# Disparar el RPC para que TODOS recarguen a la escena del lobby.
	# call_local hace que el host también ejecute _volver_al_lobby_rpc()
	# y recargue su propia escena.
	_volver_al_lobby_rpc.rpc()

@rpc("authority","call_local","reliable")
func _volver_al_lobby_rpc()->void:
	GlobalJuego.oleada = 1
	GlobalJuego.fase_actual = GlobalJuego.FaseJuego.LOBBY
	GlobalJuego.esta_pausado = false
	GlobalJuego.en_pantalla_perder = false
	GlobalJuego.fin_de_partida_disparado = false
	
	# resetear session_info
	for peer_id in GlobalJuego.session_info.keys():
		GlobalJuego.session_info[peer_id] = { # data default
			"score": 0,
			"username": GlobalJuego.session_info[peer_id].get("username", "Jugador"),
			"salud": GlobalJuego.SALUD_DEFAULT,
			"salud_maxima": GlobalJuego.SALUD_DEFAULT,
			"velocidad": 5.0,
			"resistencia": 0.0,
			"personaje": 0,
			"estado": Jugador.Estado.OLEADA,
			"ping": 0,
			"inventario": [],
			"armas_actuales": []
		}
	# resetear oleada
	GlobalJuego.oleada = 1
	GlobalJuego.fase_actual = GlobalJuego.FaseJuego.LOBBY
	
	# limpiar los listos
	jugadores_listos.clear()
	for peer_id in GlobalJuego.session_info.keys():
		jugadores_listos[peer_id]=false
	
	#eliminar el mundo (enemigos, jugadores todo)
	var mundo = obtener_mundo_actual()
	if mundo:
		mundo.queue_free()
	#cargar la escena del lobby
	get_tree().reload_current_scene()

# SALUD DEL JUGADOR

func actualizar_salud_jugador(peer_id:int, nueva_salud:int,nueva_salud_maxima:int,mostrar_efecto:bool=false)->void:
	if not GlobalJuego.un_jugador and not multiplayer.is_server():
		return
	if not GlobalJuego.session_info.has(peer_id):
		push_warning(
			"No existe el jugador %d en session_info"
			% peer_id
		)
		return

	nueva_salud = clampi(
		nueva_salud,
		0,
		nueva_salud_maxima
	)

	if GlobalJuego.un_jugador:
		_aplicar_salud_localmente(
			peer_id,
			nueva_salud,
			nueva_salud_maxima,
			mostrar_efecto
		)
	else:
		replicar_salud_jugador.rpc(
			peer_id,
			nueva_salud,
			nueva_salud_maxima,
			mostrar_efecto
		)

@rpc("authority", "call_local", "reliable")
func replicar_salud_jugador(peer_id: int,nueva_salud: int,nueva_salud_maxima: int,mostrar_efecto: bool) -> void:
	_aplicar_salud_localmente(
		peer_id,
		nueva_salud,
		nueva_salud_maxima,
		mostrar_efecto
	)

func _aplicar_salud_localmente(peer_id: int,nueva_salud: int,nueva_salud_maxima: int,mostrar_efecto: bool) -> void:
	if not GlobalJuego.session_info.has(peer_id):
		GlobalJuego.session_info[peer_id] = {}

	GlobalJuego.session_info[peer_id]["salud"] = \
		nueva_salud

	GlobalJuego.session_info[peer_id]["salud_maxima"] = \
		nueva_salud_maxima

	var jugador := GlobalJuego._obtener_jugador(peer_id)

	if jugador != null:
		jugador.aplicar_salud_local(
			nueva_salud,
			nueva_salud_maxima,
			mostrar_efecto
		)

	GlobalSignal.salud_jugador_actualizada.emit(
		peer_id,
		nueva_salud,
		nueva_salud_maxima
	)

@rpc("any_peer", "reliable") #falta aca un call_local?
func pedir_salvar_rpc(objetivo_id: int) -> void:
	if not multiplayer.is_server():
		return
	var salvador_id := multiplayer.get_remote_sender_id()
	procesar_salvar(salvador_id, objetivo_id)


func procesar_salvar(salvador_id: int, objetivo_id: int) -> void:
	var salvador := GlobalJuego._obtener_jugador(salvador_id)
	var objetivo := GlobalJuego._obtener_jugador(objetivo_id)

	if salvador == null:
		print("salvador no encontrado: ", salvador_id)
		return

	if objetivo == null:
		print("objetivo no encontrado: ", objetivo_id)
		return

	if not objetivo.estadoActual in [Jugador.Estado.CAIDO, Jugador.Estado.RECIBIENDO_AYUDA]:
		print("El jugador: ", objetivo,"no está caido")
		return

	print("Salvado!")

	salvado_rpc.rpc(objetivo_id)


@rpc("authority", "call_local", "reliable")
func salvado_rpc(objetivo_id: int) -> void: 
	var objetivo := GlobalJuego._obtener_jugador(objetivo_id)
	if objetivo == null:
		return
	objetivo.actualizar_barra()
	objetivo.polloSalvado()

# ------------------------------------------------------------
# PING PONG DE CONEXION
# ------------------------------------------------------------
@rpc("any_peer","unreliable")
func _ping_servidor(tiempo_envio:int)-> void:
	if not multiplayer.is_server():
		return
	var peer_id = multiplayer.get_remote_sender_id()
	_pong_cliente.rpc_id(peer_id,tiempo_envio)
@rpc("authority","unreliable")
func _pong_cliente(tiempo_envio:int)-> void:
	var rtt = Time.get_ticks_msec()-tiempo_envio
	_ping_actual = rtt
	GlobalSignal.mi_ping_actualizado.emit(rtt)
	_actualizar_ping_en_host.rpc_id(1,multiplayer.get_unique_id(),rtt)

@rpc("any_peer","reliable")
func _actualizar_ping_en_host(peer_id:int,ping:int)-> void:
	if not multiplayer.is_server():
		return
	if GlobalJuego.session_info.has(peer_id):
		GlobalJuego.session_info[peer_id]["ping"] = ping
		# Reenviar a todos
		_replicar_ping.rpc(peer_id, ping)
		
@rpc("authority", "call_local", "reliable") # envia el ping a todos
func _replicar_ping(peer_id: int, ping: int) -> void:
	if GlobalJuego.session_info.has(peer_id):
		GlobalJuego.session_info[peer_id]["ping"] = ping
		# Emitir señal para que la UI se actualice
		GlobalSignal.sesion_actualizada.emit(GlobalJuego.session_info)

# ------------------------------------------------------------
# CHAT DEL LOBBY
# ------------------------------------------------------------
# un cliente pide enviar un mensaje al chat
# se usa any_peer para que cualquiera pueda mandar, reliable porque importa que llegue
@rpc("any_peer","call_local","reliable")
func _enviar_mensaje_chat(texto:String) ->void:
	# si no estamos en el lobby, ignorar
	if not en_lobby:
		return
	var emisor_nombre = "Anonimo"
	#averiguar quien envio el msj
	var emisor_id := multiplayer.get_remote_sender_id()
	if emisor_id == 0:
		emisor_id = multiplayer.get_unique_id()
	if GlobalJuego.session_info.has(emisor_id):
		emisor_nombre = GlobalJuego.session_info[emisor_id]["username"]
	
	
	_replicar_mensaje_chat(emisor_id,emisor_nombre,texto,false)
	
	
@rpc("authority","call_local","reliable")
func _replicar_mensaje_chat(peer_id:int,emisor_nombre:String,texto:String,es_sistema:bool)->void:
	var lobby = get_tree().get_first_node_in_group("lobby")
	if lobby and lobby.has_method("_recibir_mensaje_chat"):
		lobby._recibir_mensaje_chat(peer_id,emisor_nombre,texto,es_sistema)

# funcion para mandar msj de sistema, no es un rpc porque el host lo llama directo y este se repkica
# helper para mensajes del sistema (avisos del host).
# no es rpc: lo llama el host directo y este lo replica.
# usamos peer_id = 0 como "sistema".
func host_mensaje_sistema(texto:String)->void:
	if not multiplayer.is_server():
		return
	_replicar_mensaje_chat(0,"",texto,true)


# ------------------------------------------------------------
# MANEJAR PANTALLA DE PERDER CN EL SCORE
# ------------------------------------------------------------

@rpc("authority","call_local","reliable")
func _mostrar_pantalla_perder_rpc(puntajes:Array) ->void:
	GlobalJuego.en_pantalla_perder = true
	GlobalSignal.partida_perdida.emit(puntajes)


# ------------------------------------------------------------
# PAUSA MULTIJUGADOR
# ------------------------------------------------------------
@rpc("any_peer", "call_local", "reliable")
func solicitar_pausa(activar: bool) -> void: # CUALQUIERO PERSONA PUEDE PAUSAR PERO SOLO ESA MISMA PERSONA PUEDE DESPAUSAR
	var peer_solicitante = multiplayer.get_remote_sender_id()
	if peer_solicitante == 0:
		peer_solicitante = multiplayer.get_unique_id()  # si es local
	
	
	# Solo el host valida y distribuye
	if not multiplayer.is_server():
		return
	
	if activar:
		# Si ya está pausado, no hacer nada (evitar doble pausa)
		if pausa_activa:
			return
		
		pausa_activa = true
		peer_que_pauso = peer_solicitante
		_aplicar_pausa.rpc(true, peer_solicitante)
	else:
		# Solo quien pausó puede despausar
		if not pausa_activa:
			return
		if peer_solicitante != peer_que_pauso:
			return
		
		pausa_activa = false
		peer_que_pauso = 0
		_aplicar_pausa.rpc(false, 0)

@rpc("authority", "reliable","call_local")
func _aplicar_pausa(activar: bool, quien_pauso: int) -> void: # el host autoriza la pausa o despausa y actualiza a todos
	
	pausa_activa = activar
	peer_que_pauso = quien_pauso
	
	# Notificar a la UI
	GlobalSignal.pausa_cambiada.emit(activar, quien_pauso)
	get_tree().paused = activar
