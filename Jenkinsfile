pipeline {
    agent { label 'jenkins-agent' }   

    options {
        timeout(time: 60, unit: 'MINUTES')
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '10'))
    }

    environment {
        SCANNER_HOME      = tool 'sonar-scanner'
        SONAR_SCANNER_OPTS = '-Xmx512m'
        IMAGE_NAME        = 'netflix'
    }

    stages {
        stage('Checkout') {
            steps { checkout scm }
        }

        stage('SonarQube Analysis') {
            steps {
                withSonarQubeEnv('sonar-server') {
                    sh '''
                        ${SCANNER_HOME}/bin/sonar-scanner \
                          -Dsonar.projectKey=Netflix \
                          -Dsonar.projectName=Netflix \
                          -Dsonar.sources=src \
                          -Dsonar.javascript.node.maxspace=768
                    '''
                }
            }
        }

        stage('Quality Gate') {
            steps {
                timeout(time: 10, unit: 'MINUTES') {
                    waitForQualityGate abortPipeline: true
                }
            }
        }

        stage('Trivy FS Scan') {
            steps {
                sh 'trivy fs --skip-db-update --severity HIGH,CRITICAL --exit-code 0 -o trivy-fs.txt .'
            }
        }

        stage('Docker Build') {
            steps {
                withCredentials([string(credentialsId: 'tmdb-api-key', variable: 'TMDB_KEY')]) {
                    sh 'docker build --secret id=tmdb_key,env=TMDB_KEY -t ${IMAGE_NAME}:${BUILD_NUMBER} .'
                }
            }
        }
    }

    post {
        always {
            archiveArtifacts artifacts: 'trivy-*.txt', allowEmptyArchive: true
        }
    }
}
