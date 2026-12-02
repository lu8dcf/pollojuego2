extends CharacterBody3D

class_name Jugador

@onready var multiplayer_synchronizer: MultiplayerSynchronizer = $MultiplayerSynchronizer
@export var sensitivity: float = 0.002

@onready var mi_peer_id: int = get_multiplayer_authority()

const SPEED := 5.0
const JUMP_VELOCITY := 4.5

var velocidad := 5.0
var resistencia := 0.2


var joystick: Joystick = null

#POWERUPP
var escudoEscena = preload("res://scenes/habilidad/escudo.tscn")
@onready var containerHabilidad: Node3D = get_tree().get_first_node_in_group("contenedor_habilidades")
@onready var timer_powerUp = $powerUp

@onready var camera_3d: Camera3D = $camaraRig/OffsetRig/Camera3D
@onready var nameplate: Label3D = %Nameplate
@onready var player_ui: PlayerUI = %Player_UI
#@onready var nodoJugador: Node3D = $jugador

@onready var timer_caido: Timer = $timer_caido
@onready var timer_salvar: Timer = $timer_salvar

@onready var barraVida = $barraVida

var pollo = null

enum Estado {
OLEADA,
CAIDO,
MUERTE,
TIENDA,
DASH,
AYUDANDO,
RECIBIENDO_AYUDA
}

@export var estadoActual: Estado = Estado.OLEADA

var ultimoEstado : Estado = Estado.OLEADA
var salud := 100
var salud_maxima = 100
var objetivo_actual: Node = null
var misDatos =[]

#DASH
const DASH_SPEED := 40.0
const DASH_DURATION := 1.33
var direccion_dash := Vector3.ZERO
var tiempo_dash := 0.0

#------------------------------------------------------------METODOS

func _enter_tree() -> void:
	if GlobalJuego.un_jugador:
		set_multiplayer_authority(1)
		return

	var id := int(name)

	if id <= 0:
		id = 1

	set_multiplayer_authority(id)



@rpc("authority", "call_local", "reliable")
func crear_pollo_en_red(tipo_elegido: int) -> void:
	print("[Jugador] crear_pollo_en_red. estadoActual=", estadoActual, " tipo=", tipo_elegido)
	estadoActual = Estado.OLEADA
	ultimoEstado = Estado.OLEADA
	var tipo_pollo_enum :PolloFactory.TipoPollo = tipo_elegido 
	
	#como es funcion static, puedo acceder a los datos que necesito
	var datos_pollo = PolloFactory.obtener_datos(tipo_pollo_enum) 
	
	#me copio los datos que me interesa
	if not datos_pollo.is_empty():
		self.salud_maxima = datos_pollo.get("salud_maxima")
		self.salud = self.salud_maxima
		self.velocidad = datos_pollo.get("velocidad")
		self.resistencia = datos_pollo.get("resistencia")
		misDatos = [velocidad,resistencia]
	
	var peer_id := int(name)
	if GlobalJuego.un_jugador or multiplayer.is_server():
		Network.registrar_datos_pollos(
			peer_id,
			tipo_elegido,
			salud,
			salud_maxima,
			velocidad,
			resistencia
		)
	#saco nodos viejos
	for child in get_children():
		if child is Pollo:
			child.queue_free()

	#instancio el nodo pollo (visual y habilidad)
	var pollo_nuevo = PolloFactory.crear(tipo_pollo_enum, self)

	if pollo_nuevo == null:
		return

	pollo_nuevo.name = "Pollo"

	if GlobalJuego.un_jugador:
		pollo_nuevo.set_multiplayer_authority(1, true)
	else:
		pollo_nuevo.set_multiplayer_authority(
			get_multiplayer_authority(),
			true
		)

	add_child(pollo_nuevo, true)
	pollo = pollo_nuevo


func _ready() -> void:
	print("[Jugador] _ready. name=", name, " un_jugador=", GlobalJuego.un_jugador, " estadoActual=", estadoActual, " authority=", get_multiplayer_authority())
	add_to_group("Jugadores")
	nameplate.text = name
	player_ui.hide()
	if not GlobalSignal.enviar_joystick.is_connected(recibir_joystick):
		GlobalSignal.enviar_joystick.connect(recibir_joystick)# para obtener el joystick
	if is_multiplayer_authority() or GlobalJuego.un_jugador:
		if player_ui and player_ui.has_method("iniciar_ciclo_de_fases"):
			player_ui.iniciar_ciclo_de_fases()
			
		# MODO UN JUGADOR
		await get_tree().process_frame
		if camera_3d:
			camera_3d.current = true
		ready_client_visuals()
		return
	
	# MODO MULTIJUGADOR
	if not GlobalJuego.un_jugador:
		if not is_multiplayer_authority():
			if camera_3d:
				camera_3d.current = false
			player_ui.hide()
			set_process(false)
			set_physics_process(false)
			return
		await get_tree().process_frame
		if camera_3d:
			camera_3d.current = true
		ready_client_visuals()
	
	if GlobalSignal.has_signal("sesion_actualizada"):
		if not GlobalSignal.sesion_actualizada.is_connected(_on_sesion_actualizada):
			GlobalSignal.sesion_actualizada.connect(_on_sesion_actualizada)
	

func _on_sesion_actualizada(info:Dictionary)->void:
	var peer_id :int = int(name)
	if not info.has(peer_id):
		return
	var mi_info :Dictionary=info[peer_id]
	var salud_remota :int = mi_info.get("salud",salud)
	var salud_max_remota :int = mi_info.get("salud_maxima",salud_maxima)
	
	if salud_remota == salud and salud_max_remota == salud_maxima:
		return
	
	aplicar_salud_local(salud_remota,salud_max_remota,false)

func recibir_joystick(j: Joystick) -> void:
	joystick = j
	
func ready_client_visuals() -> void:
	player_ui.show()
	if GlobalJuego.nombre_jugador:
		nameplate.text = GlobalJuego.nombre_jugador

	camera_3d.current = true

#-------------------------------------------------------------------------INPUT
func _unhandled_input(event: InputEvent) -> void:
	if not is_multiplayer_authority():
		return
	if not puede_interactuar():
		return

	if event.is_action_pressed("ayudar"): #l
		if estadoActual == Estado.CAIDO:
			return
		if objetivo_actual == null:
			return
		empezar_salvar()


func _process(_delta: float) -> void:
	
	if not is_multiplayer_authority():
		return
	if pollo == null:
		return
		
	if Input.is_action_just_pressed("habilidad"): # K
		if puede_usar_habilidad():
			pollo.usar_habilidad()

	if Input.is_action_just_pressed("menu"):
		#estadoActual = Estado.TIENDA
		open_menu(player_ui.menu.visible)
		return
		
	if Input.is_action_just_pressed("test_caido"): # M

		cambiar_estado(Estado.CAIDO) 
		pedir_ayuda()


#-------------------------------------------------------------------------MENU
func open_menu(current_visibility: bool) -> void:
	player_ui.menu.visible = !current_visibility
	player_ui.controls_root.visible = current_visibility
	if player_ui.menu.visible:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	else:
		Input.set_mouse_mode(Input.MOUSE_MODE_HIDDEN)


#------------------------------------------------------------------ESTADOS - CONSULTAS

func puede_moverse() -> bool:
	return estadoActual == Estado.OLEADA

func puede_disparar() -> bool:
	return estadoActual in [Estado.OLEADA,Estado.CAIDO]

func puede_usar_habilidad() -> bool:
	return estadoActual in [Estado.OLEADA,Estado.DASH]

func puede_interactuar() -> bool:
	return estadoActual == Estado.OLEADA
	
func puede_recibir_danio():
	return estadoActual in [Estado.OLEADA, Estado.AYUDANDO]

func puede_cambiar_arma():
	return estadoActual == Estado.OLEADA
func puede_recibir_ayuda():
	return estadoActual == Estado.CAIDO
	
func esta_vivo() -> bool:
	return estadoActual != Estado.MUERTE
	#return not estadoActual in [Estado.MUERTE, Estado.CAIDO]
#---------------------------------------------------------------ENTRAR ESTADOS

func entrar_caido() -> void:
	estado_caido_rpc.rpc() #al servidor!


func entrar_muerte() -> void:
	timer_caido.stop()
	print("personaje muerto")
	salud = 0
	velocity = Vector3.ZERO


func entrar_oleada() -> void:
	timer_caido.stop()

func entrar_tienda() -> void:
	velocity = Vector3.ZERO

func entrar_recibiendo_ayuda():
	velocity = Vector3.ZERO

func entrar_dash() -> void:
	pass
func entrar_ayudando():
	pass


#------------------------------------------------------------------------CAMBIAR ESTADO
func cambiar_estado(nuevo_estado: Estado) -> void:
	#if(not is_multiplayer_authority()):
		#return
	if estadoActual == nuevo_estado:
		return
	ultimoEstado = estadoActual
	estadoActual = nuevo_estado
	# proceso el cambio directo si somos server
	if multiplayer.is_server():
		servidor_procesar_cambio_estado(nuevo_estado)
		
	else:
		# Si somos un Cliente, le pido al Servidor
		solicitar_cambio_estado_rpc.rpc_id(1, nuevo_estado)

@rpc("any_peer", "reliable")
func solicitar_cambio_estado_rpc(nuevo_estado: int) -> void:
	if not multiplayer.is_server():
		return
		
	# Compruebo que el cliente que envio el RPC sea el duenio de este personaje
	if multiplayer.get_remote_sender_id() != mi_peer_id:
		return
		
	servidor_procesar_cambio_estado(nuevo_estado as Estado)

func revivir_para_tienda()->void:
	if timer_caido:
		timer_caido.stop() # parar el timer de caido si lo estaba durante la tienda
	
	if barraVida:
		barraVida.reiniciar_barra()
		
	
	cambiar_estado(Estado.OLEADA)
	if pollo and pollo.has_method("cambiarAnimacion"):
		pollo.cambiarAnimacion("esqueleto de pollo1|caminar")


#El servidor aplica el cambio y lo comparte
func servidor_procesar_cambio_estado(nuevo_estado: Estado) -> void:
	sincronizar_estado_en_red.rpc(nuevo_estado)


#sincronizo con los demas nodos
@rpc("any_peer", "call_local", "reliable")
func sincronizar_estado_en_red(nuevo_estado: int) -> void:
	#SOLO el Servidor tiene permitido ejecutar la logica
	if not multiplayer.is_server():
		# si un cliente recibe esto desde la red, verifica si quien lo envio fue el Servidor
		if multiplayer.get_remote_sender_id() != 1:
			return
	var estado_anterior = estadoActual
	ultimoEstado = estado_anterior
	estadoActual = nuevo_estado as Estado
	
	#ejecuto
	match estadoActual:
		Estado.CAIDO:
			entrar_caido()
			pollo.cambiarAnimacion("esqueleto de pollo1|muerte")
			#print("ESTADO: Caido" , mi_peer_id)
		Estado.MUERTE:
			entrar_muerte()
		Estado.OLEADA:
			entrar_oleada()
			pollo.cambiarAnimacion("esqueleto de pollo1|caminar")
			#print("ESTADO: Oleada" , mi_peer_id)
		Estado.TIENDA:
			entrar_tienda()
		Estado.DASH:
			entrar_dash()
			pollo.cambiarAnimacion("esqueleto de pollo1|rodar")
		Estado.AYUDANDO:
			entrar_ayudando()
			pollo.cambiarAnimacion("esqueleto de pollo1|volar")
			#print("ESTADO: ayudando" , mi_peer_id)
		Estado.RECIBIENDO_AYUDA:
			#entrar_recibiendo_ayuda()
			#if pollo != null and pollo.has_method("flash_verde"):
				#pollo.flash_verde()
			#if timer_caido != null:
				#timer_caido.stop()
			recibiendoAyuda()
			#print("ESTADO: Recibiendo_ayuda", mi_peer_id)



	# comprobar si todos los jugadores murieron
	if multiplayer.is_server():
		if estadoActual == Estado.CAIDO or estadoActual == Estado.MUERTE:
			GlobalJuego.chequear_fin_multijugador()
			
#-----------------------------------------------------------------------------DASH

func iniciar_dash() -> void:
	direccion_dash = pollo.global_transform.basis.z
	direccion_dash = direccion_dash.normalized()
	tiempo_dash = DASH_DURATION
	cambiar_estado(Estado.DASH)

func procesar_dash(delta: float) -> void:
	tiempo_dash -= delta
	velocity = direccion_dash * DASH_SPEED
	move_and_slide()
	if tiempo_dash <= 0.0:
		terminar_dash()

func terminar_dash() -> void:
	velocity = Vector3.ZERO
	direccion_dash = Vector3.ZERO
	cambiar_estado(Estado.OLEADA)

#--------------------------------------------------------------------PHYSICS PROCESSS
#func _physics_process(delta: float) -> void:
func _physics_process(delta: float) -> void:

	#if is_multiplayer_authority() or multiplayer.is_server():
	#if not is_multiplayer_authority() and not multiplayer.is_server(): 
		#return 
	
	if not is_multiplayer_authority():
		return
	if pollo == null:
		return
	match estadoActual:
		Estado.OLEADA:
			#if(not multiplayer.is_server()):
				#print(">>> ENTRA OLEADA")
			procesar_movimiento(delta)

		Estado.DASH:
			#if(not multiplayer.is_server()):
				#print(">>> ENTRA DASH")
			procesar_dash(delta)

		Estado.CAIDO:
			#if(not multiplayer.is_server()):
				#print(">>> ENTRA CAIDO")
			procesar_caido()

		Estado.MUERTE:
			#if(not multiplayer.is_server()):
				#print(">>> ENTRA MUERTE")
			procesar_muerte()

		Estado.TIENDA:
			#if(not multiplayer.is_server()):
				#print(">>> ENTRA TIENDA")
			procesar_tienda()
			
		Estado.AYUDANDO:
			procesar_ayudando()
			procesar_salvar()
		Estado.RECIBIENDO_AYUDA:
			procesar_recibiendo_ayuda()
#----------------------------------------------------------------------MOVIMIENTO NORMAL

func procesar_movimiento(delta: float) -> void:
	# GRAVEDAD
	if not is_on_floor():
		velocity += get_gravity() * delta
	# INPUT
	var direction := Vector3.ZERO
	# Joystick
	if (joystick != null and is_instance_valid(joystick) and joystick.direccion != Vector2.ZERO):
		direction = (transform.basis *Vector3(joystick.direccion.x,0,joystick.direccion.y)).normalized()

	# Teclado
	else:
		var input_dir := Input.get_vector("left","right","forward","backward")
		direction = (transform.basis *Vector3(input_dir.x,0,input_dir.y)).normalized()

	# VELOCIDAD
	if direction != Vector3.ZERO:
		velocity.x = direction.x * velocidad
		velocity.z = direction.z * velocidad
		if is_multiplayer_authority():
			pollo.mirar_hacia(direction, delta) #ROTACION POLLO
	else:
		velocity.x = move_toward(velocity.x,0,velocidad)
		velocity.z = move_toward(velocity.z,0,velocidad)
	
	if(velocity != Vector3.ZERO):
		pollo.cambiarAnimacion("esqueleto de pollo1|caminar")
	else:
		pollo.detenerAnimacion()
	move_and_slide()

#------------------------------------------------------------------------PROCESAR

func procesar_caido() -> void:
	velocity = Vector3.ZERO
	
func procesar_muerte() -> void:
	velocity = Vector3.ZERO

func procesar_tienda() -> void:
	velocity = Vector3.ZERO
	
func procesar_ayudando() -> void:
	velocity = Vector3.ZERO

func procesar_recibiendo_ayuda() -> void:
	velocity = Vector3.ZERO
#---------------------------------------------------------------#SISTEMA DE SALVAR

func procesar_salvar() -> void:
	if timer_salvar.is_stopped(): #si no se hizo durante el tiempo definidp
		cancelar_salvar()
		return
	if not Input.is_action_pressed("ayudar"): #L
		cancelar_salvar()
		return
	if objetivo_actual == null: #
		cancelar_salvar()
		return
	if estadoActual != Estado.AYUDANDO:#
		cancelar_salvar()

func empezar_salvar() -> void:
	if estadoActual == Estado.OLEADA:
		cambiar_estado(Estado.AYUDANDO)
	else:
		return
	if objetivo_actual == null:
		return
	if not timer_salvar.is_stopped():
		return
	timer_salvar.start()
	
	#Aviso al servidor que este objetivo recibe ayuda
	var objetivo_id := int(objetivo_actual.name)
	solicitar_recibir_ayuda_rpc.rpc_id(1, objetivo_id)

@rpc("any_peer", "reliable")
func solicitar_recibir_ayuda_rpc(objetivo_id: int) -> void:
	if not multiplayer.is_server():
		return
	# Buscamos al jugador objetivo y le cambiamos el estado a RECIBIENDO_AYUDA desde el servidor
	var jugador_objetivo = GlobalJuego._obtener_jugador(objetivo_id)
	if jugador_objetivo != null:
		jugador_objetivo.cambiar_estado(Estado.RECIBIENDO_AYUDA)

func recibiendoAyuda() -> void:
	if pollo != null and pollo.has_method("flash_verde"):
		pollo.flash_verde()
	if timer_caido != null:
		timer_caido.stop()
	#print("ESTADO: Recibiendo_ayuda", mi_peer_id)
	
func cancelar_salvar() -> void:
	if timer_salvar.is_stopped():
		return
	timer_salvar.stop()

	if objetivo_actual != null:
		var objetivo_id := int(objetivo_actual.name)
		solicitar_cancelar_ayuda_rpc.rpc_id(1, objetivo_id)
		
	cambiar_estado(Estado.OLEADA)
	objetivo_actual = null #limpio objetivo actual

@rpc("any_peer", "reliable")
func solicitar_cancelar_ayuda_rpc(objetivo_id: int) -> void:
	if not multiplayer.is_server():
		return
	var jugador_objetivo = GlobalJuego._obtener_jugador(objetivo_id)
	if jugador_objetivo != null:
		# Si cancela,el objetivo debe volver a CAIDO y reinciar su timer de muerte
		jugador_objetivo.cambiar_estado(Estado.CAIDO)
		if jugador_objetivo.has_node("timer_caido"):
			jugador_objetivo.timer_caido.start()
		

func _on_timer_salvar_timeout() -> void:
	if objetivo_actual == null:
		return
	if estadoActual != Estado.AYUDANDO:
		return
	if not Input.is_action_pressed("ayudar"):
		return
	var objetivo_id := int(objetivo_actual.name)
	pedir_salvar(objetivo_id)
	cambiar_estado(Estado.OLEADA)
	

@rpc("any_peer")
func pedir_ayuda() -> void:
	print("Ayuda!")


func pedir_salvar(objetivo_id: int) -> void:
	if multiplayer.is_server():
		Network.procesar_salvar(multiplayer.get_unique_id(), objetivo_id) #si es el server esto
	else:
		Network.pedir_salvar_rpc.rpc_id(1, objetivo_id) #si es cliente, esto
	objetivo_actual = null


#------------------------------------------------------------DETECCION DE AYUDA

func _on_deteccion_ayuda_area_entered(area: Area3D) -> void:
	var otro_jugador = area.get_parent()
   
	if otro_jugador is Jugador and otro_jugador != self and otro_jugador.estadoActual == Estado.CAIDO:
		objetivo_actual = otro_jugador


func _on_deteccion_ayuda_area_exited(area: Area3D) -> void:
	if objetivo_actual == area.get_parent():
		objetivo_actual = null
		

#------------------------------------------------------------------------TIMER CAIDO y morir
func _on_timer_caido_timeout() -> void:
	if not is_multiplayer_authority():
		return
	if estadoActual != Estado.CAIDO:
		return
	morir_rpc.rpc(int(name))

@rpc("any_peer", "call_local", "reliable")
func morir_rpc(jugador_id: int) -> void:
	var jugador := GlobalJuego._obtener_jugador(jugador_id)
	if jugador == null:
		return
	cambiar_estado(Estado.MUERTE)
	jugador.morir()

@rpc("any_peer", "call_local", "reliable")
func estado_caido_rpc() -> void:
	timer_caido.start()
	barraVida.visible = false

func morir():
	print("jugador ha muerto!")
	#flash_claro.rpc()
	
#-------------------------------------------------------------------SALVADOO

func actualizar_barra():
	barraVida.reiniciar_barra()
	

func polloSalvado():
	if timer_caido != null:
		timer_caido.stop()
	if pollo != null:
		pollo.cambiarAnimacion("esqueleto de pollo1|volar")
	
	# El servidor ejecuta la animacion y luego va a oleada
	if multiplayer.is_server():
		await get_tree().create_timer(1.8).timeout
		
		cambiar_estado(Estado.OLEADA)
		var peer_id := int(name)
		Network.actualizar_salud_jugador(peer_id, salud_maxima, salud_maxima, false)
	
#--------------------------------------------------------------------------DANIO

func recibir_dano(dano: int):
	# solamente el host aplica daño.
	if not GlobalJuego.un_jugador and not multiplayer.is_server():
		return
	if not puede_recibir_danio():
		return

	
	var danio_mitigado = dano * (1.0 - resistencia)
	var vida_actual = salud - danio_mitigado
	#flash_rojo.rpc(get_multiplayer_authority())  # aviso a todos que brille
	if vida_actual <= 0:
		cambiar_estado(Estado.CAIDO)
	salud = int(vida_actual)

	if dano <= 0:
		return

	var nueva_salud = max(salud - danio_mitigado,	0)

	var peer_id := int(name)

	Network.actualizar_salud_jugador(peer_id,nueva_salud,salud_maxima,true)

	if nueva_salud <= 0:
		cambiar_estado(Estado.CAIDO)
		if GlobalJuego.un_jugador:
			GlobalJuego.terminar_partida_un_jugador()



func aplicar_salud_local(nueva_salud: int,nueva_salud_maxima: int,mostrar_efecto: bool) -> void:
	salud = nueva_salud
	salud_maxima = nueva_salud_maxima

	if mostrar_efecto and is_instance_valid(pollo):
		pollo.flash_rojo()

	var porcentaje := 0.0

	if salud_maxima > 0:
		porcentaje = float(salud) / float(salud_maxima)

	if barraVida != null:
		barraVida.bajarVida(porcentaje)

		# esta barra solamente se muestra al propietario.
		barraVida.visible = \
			GlobalJuego.un_jugador \
			or is_multiplayer_authority()

#-------------------------------------------------------------------------------POWERUP

func powerup_escudo():
	var escudo = escudoEscena.instantiate()
	escudo.set_multiplayer_authority(mi_peer_id)
	
	escudo.tiempo_de_vida = 5.0 
	containerHabilidad.add_child(escudo, true)
	escudo.inicializar(self)

func powerup_velocidad():
	velocidad *=1.5;
	timer_powerUp.start()

func _on_power_up_timeout() -> void:
	velocidad = misDatos[0]
	resistencia = misDatos[1]
